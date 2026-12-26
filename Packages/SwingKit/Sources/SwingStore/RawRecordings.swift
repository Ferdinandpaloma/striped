import Foundation
import SwingCore

/// Append-only `MotionCodec` files: `<root>/<session>/<source>.swb`. Used from one actor only.
struct RawRecordings {
    let root: URL
    /// Files checked for a torn final batch since launch.
    private var verified: Set<URL> = []

    init(root: URL) { self.root = root }

    private func folder(_ session: UUID) -> URL { root.appending(path: session.uuidString, directoryHint: .isDirectory) }

    mutating func append(_ batch: MotionBatch) throws {
        guard !batch.samples.isEmpty else { return }
        let directory = folder(batch.sessionID)
        let file = directory.appending(path: "\(batch.source.rawValue).swb")
        let data = try MotionCodec.encode(batch)
        let manager = FileManager.default
        if !manager.fileExists(atPath: file.path) {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: fileProtection)
            guard manager.createFile(atPath: file.path, contents: nil, attributes: fileProtection) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: file.path])
            }
        } else if !verified.contains(file) {
            // An interrupted write would otherwise hide everything appended after it.
            let existing = try Data(contentsOf: file, options: .mappedIfSafe)
            let length = Self.intactLength(existing)
            if length < existing.count {
                let handle = try FileHandle(forWritingTo: file)
                defer { try? handle.close() }
                try handle.truncate(atOffset: UInt64(length))
            }
        }
        verified.insert(file)

        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        do { try handle.write(contentsOf: data) } catch {
            // A partial batch (disk full) must not precede later ones.
            if (try? handle.truncate(atOffset: end)) == nil { verified.remove(file) }
            throw error
        }
    }

    /// Time-ordered without duplicate timestamps.
    func capture(_ session: UUID, in range: ClosedRange<TimeInterval>? = nil) throws -> MotionCapture {
        var capture = MotionCapture()
        for source in SensorSource.allCases {
            let file = folder(session).appending(path: "\(source.rawValue).swb")
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            var samples = MotionCodec.decodeAll(try Data(contentsOf: file, options: .mappedIfSafe), in: range)
                .flatMap(\.samples).filter { $0.timestamp.isFinite }
            if zip(samples, samples.dropFirst()).contains(where: { $0.timestamp >= $1.timestamp }) {
                samples.sort { $0.timestamp < $1.timestamp }
                var last = -Double.infinity
                samples.removeAll { sample in
                    defer { last = sample.timestamp }
                    return sample.timestamp == last
                }
            }
            if !samples.isEmpty { capture.streams[source] = samples }
        }
        return capture
    }

    /// nil deletes every recording.
    mutating func delete(_ session: UUID?) throws {
        let target = session.map(folder) ?? root
        verified = session == nil ? [] : verified.filter { $0.deletingLastPathComponent().lastPathComponent != target.lastPathComponent }
        if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
        if session == nil { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: fileProtection) }
    }

    /// Length of the leading run of complete batches; see `MotionCodec` for the layout.
    static func intactLength(_ data: Data) -> Int {
        struct Header: Decodable { var count: Int }
        var offset = 0
        while offset + 8 <= data.count {
            let base = data.startIndex + offset
            guard data[base..<(base + 4)].elementsEqual("SWB1".utf8) else { break }
            let headerLength = (0..<4).reduce(0) { $0 | Int(data[base + 4 + $1]) << (8 * $1) }
            guard headerLength <= 65_536, offset + 8 + headerLength <= data.count,
                  let header = try? JSONDecoder().decode(Header.self, from: data[(base + 8)..<(base + 8 + headerLength)]),
                  header.count >= 0, header.count <= (data.count - offset - 8 - headerLength) / 64 else { break }
            offset += 8 + headerLength + header.count * 64
        }
        return offset
    }
}

/// Practice continues with the phone locked in a pocket, so files must stay writable after the first unlock.
var fileProtection: [FileAttributeKey: Any]? {
    #if os(iOS)
    [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
    #else
    nil
    #endif
}
