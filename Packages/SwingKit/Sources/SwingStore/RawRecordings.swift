import Foundation
import SwingCore

/// Append-only `MotionCodec` files: `<root>/<session>/<source>.swb`. Used from one actor only.
struct RawRecordings {
    let root: URL
    /// Files checked for a torn final batch since launch.
    private var verified: Set<URL> = []
    /// Indexes of the session read last; finding the batches of a long recording again for every swing is slow.
    private var indexes: [URL: RecordingIndex] = [:]

    init(root: URL) { self.root = root }

    private func folder(_ session: UUID) -> URL { root.appending(path: session.uuidString, directoryHint: .isDirectory) }
    func file(_ session: UUID, _ source: SensorSource) -> URL { folder(session).appending(path: "\(source.rawValue).swb") }

    mutating func append(_ batch: MotionBatch) throws {
        guard !batch.samples.isEmpty else { return }
        let file = file(batch.sessionID, batch.source)
        let data = try MotionCodec.encode(batch)
        let manager = FileManager.default
        if !manager.fileExists(atPath: file.path) {
            try manager.createDirectory(at: folder(batch.sessionID), withIntermediateDirectories: true, attributes: fileProtection)
            guard manager.createFile(atPath: file.path, contents: nil, attributes: fileProtection) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: file.path])
            }
        } else if !verified.contains(file) {
            // An interrupted write would otherwise hide everything appended after it.
            let existing = try Data(contentsOf: file, options: .mappedIfSafe)
            var index = RecordingIndex()
            index.extend(with: existing)
            if index.length < existing.count {
                let handle = try FileHandle(forWritingTo: file)
                defer { try? handle.close() }
                try handle.truncate(atOffset: UInt64(index.length))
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
    mutating func capture(_ session: UUID, in range: ClosedRange<TimeInterval>) throws -> MotionCapture {
        var capture = MotionCapture()
        for source in SensorSource.allCases {
            var samples: [MotionSample] = []
            try read(session, source, in: range) { samples += $0 }
            if !samples.isEmpty { capture.streams[source] = samples }
        }
        return capture
    }

    /// Time of the first sample of any sensor at or after `time`.
    mutating func nextTime(_ session: UUID, from time: TimeInterval) throws -> TimeInterval? {
        var next: TimeInterval?
        for source in SensorSource.allCases {
            guard let (data, index) = try open(session, source) else { continue }
            for batch in index.batches where batch.times.upperBound >= time && batch.times.lowerBound < next ?? .infinity {
                // Only a batch that began earlier has to be searched.
                let first = batch.times.lowerBound >= time ? batch.times.lowerBound
                    : MotionCodec.decodeAll(data[batch.bytes], in: time...batch.times.upperBound).flatMap(\.samples).map(\.timestamp).min()
                next = [next, first].compactMap { $0 }.min()
            }
        }
        return next
    }

    /// Calls `body` with consecutive pieces of the recording, in time order and without duplicate timestamps,
    /// so that a long recording never has to be in memory as a whole.
    mutating func read(_ session: UUID, _ source: SensorSource, in range: ClosedRange<TimeInterval>? = nil, pieceSize: Int = 5_000,
                       _ body: ([MotionSample]) throws -> Void) throws {
        guard let (data, index) = try open(session, source) else { return }
        // Late batches sit behind newer ones in the file.
        let batches = index.batches.filter { range?.overlaps($0.times) ?? true }.sorted { $0.times.lowerBound < $1.times.lowerBound }
        var start = 0
        while start < batches.count {
            var end = start, count = 0, newest = -Double.infinity
            // Batches that overlap in time stay together, so each piece can be ordered by itself.
            while end < batches.count, count < pieceSize || batches[end].times.lowerBound <= newest {
                count += batches[end].count
                newest = max(newest, batches[end].times.upperBound)
                end += 1
            }
            try autoreleasepool {
                var samples: [MotionSample] = []
                samples.reserveCapacity(count)
                for batch in batches[start..<end] {
                    for decoded in MotionCodec.decodeAll(data[batch.bytes], in: range) { samples += decoded.samples }
                }
                let isOrdered = zip(samples, samples.dropFirst()).allSatisfy { $0.timestamp < $1.timestamp }
                if !isOrdered || !(samples.first?.timestamp.isFinite ?? true) || !(samples.last?.timestamp.isFinite ?? true) {
                    samples.removeAll { !$0.timestamp.isFinite }
                    samples.sort { $0.timestamp < $1.timestamp }
                    var last = -Double.infinity
                    samples.removeAll { sample in
                        defer { last = sample.timestamp }
                        return sample.timestamp == last
                    }
                }
                if !samples.isEmpty { try body(samples) }
            }
            start = end
        }
    }

    /// Wall clock minus monotonic clock of the device that recorded the stream, when it said so.
    mutating func wallClockOffset(_ session: UUID, _ source: SensorSource) throws -> TimeInterval? {
        try open(session, source)?.index.wallClockOffset
    }

    private mutating func open(_ session: UUID, _ source: SensorSource) throws -> (data: Data, index: RecordingIndex)? {
        let file = file(session, source)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        if indexes.keys.contains(where: { $0.deletingLastPathComponent() != file.deletingLastPathComponent() }) { indexes = [:] }
        var index = indexes.removeValue(forKey: file) ?? RecordingIndex()
        index.extend(with: data)
        indexes[file] = index
        return (data, index)
    }

    /// Moves a finished copy of a recording into place. Keeps what is there when that is longer.
    mutating func install(_ copy: URL, session: UUID, source: SensorSource) throws {
        let manager = FileManager.default, target = file(session, source)
        func size(_ url: URL) -> Int { (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
        try manager.createDirectory(at: folder(session), withIntermediateDirectories: true, attributes: fileProtection)
        if manager.fileExists(atPath: target.path) {
            guard size(copy) > size(target) else { return }
            try manager.removeItem(at: target)
        }
        try manager.moveItem(at: copy, to: target)
        verified.remove(target)
        indexes[target] = nil
    }

    /// nil deletes every recording.
    mutating func delete(_ session: UUID?) throws {
        let target = session.map(folder) ?? root
        indexes = [:]
        verified = session == nil ? [] : verified.filter { $0.deletingLastPathComponent().lastPathComponent != target.lastPathComponent }
        if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
        if session == nil { try Self.makeRoot(root) }
    }

    /// Roughly 50 MB per hour and only needed to re-run analysis, so left out of iPhone backups. Results stay in them.
    static func makeRoot(_ root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: fileProtection)
        var root = root, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
    }
}

/// Where each complete batch of a recording is and what time it covers; see `MotionCodec` for the layout.
struct RecordingIndex {
    struct Batch {
        var bytes: Range<Int>
        var times: ClosedRange<TimeInterval>
        var count: Int
    }
    private struct Header: Decodable { var count: Int; var wallClockOffset: TimeInterval? }

    /// Length of the leading run of complete batches.
    private(set) var length = 0
    private(set) var batches: [Batch] = []
    private(set) var wallClockOffset: TimeInterval?

    /// Adds what was appended to the file since the last call.
    mutating func extend(with data: Data) {
        if data.count < length { self = RecordingIndex() }
        let decoder = JSONDecoder()
        while length + 8 <= data.count {
            let base = data.startIndex + length
            guard data[base..<(base + 4)].elementsEqual("SWB1".utf8) else { break }
            let headerLength = (0..<4).reduce(0) { $0 | Int(data[base + 4 + $1]) << (8 * $1) }
            guard headerLength <= 65_536, length + 8 + headerLength <= data.count,
                  let header = try? decoder.decode(Header.self, from: data[(base + 8)..<(base + 8 + headerLength)]),
                  header.count >= 0, header.count <= (data.count - length - 8 - headerLength) / 64 else { break }
            let samples = length + 8 + headerLength, end = samples + header.count * 64
            var first = Double.infinity, last = -Double.infinity
            data.withUnsafeBytes { bytes in
                for i in 0..<header.count {
                    let time = Double(bitPattern: UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: samples + i * 64, as: UInt64.self)))
                    if time.isFinite { first = min(first, time); last = max(last, time) }
                }
            }
            if first <= last { batches.append(Batch(bytes: length..<end, times: first...last, count: header.count)) }
            wallClockOffset = wallClockOffset ?? header.wallClockOffset
            length = end
        }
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
