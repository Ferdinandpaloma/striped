import CryptoKit
import Foundation
import SwingCore

/// Everything in the store in one file, for moving to another iPhone. Written and read as a stream.
///
/// Layout, integers little-endian: "SWBACKUP", UInt32 `formatVersion`, then records. A record is a UInt32 header
/// length, a JSON `Header`, `length` payload bytes, and the SHA-256 of header and payload. Kinds, in this order:
/// - `info`: JSON with `createdAt` and `appVersion`
/// - `settings`: `UserSettings`, `calibrations`: array of `SensorCalibration`, both JSON
/// - per session, `recording` for each source (concatenated `MotionCodec` batches), then `session` (JSON `SessionRecord`)
/// - `end`, without payload. A file without it was cut short.
///
/// Readers skip kinds they do not know. Anything else that older readers would misunderstand needs a new version.
enum Backup {
    static let magic = Data("SWBACKUP".utf8)
    static let formatVersion: UInt32 = 1
    static let fileExtension = "swingbackup"
    fileprivate static let pieceSize = 1 << 20

    enum Kind: String { case info, settings, calibrations, recording, session, end }

    struct Header: Codable, Equatable {
        var kind: String
        var length: Int
        var session: UUID?
        var source: String?
    }

    struct Info: Codable { var createdAt: Date; var appVersion: String? }

    /// Also covers a file cut short.
    static let damaged = SwingError.corruptData("This backup is incomplete or damaged. Try copying the file again.")
}

struct BackupWriter {
    let file: OutputFile

    init(folder: URL) throws {
        file = try OutputFile(folder: folder, suffix: ".\(Backup.fileExtension)")
        try file.write(Backup.magic + Self.bytes(Backup.formatVersion))
    }

    private static func bytes(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }

    private func begin(_ header: Backup.Header) throws -> SHA256 {
        let data = try StoreJSON.encoder.encode(header)
        try file.write(Self.bytes(UInt32(data.count)) + data)
        var hash = SHA256()
        hash.update(data: data)
        return hash
    }

    func write(_ kind: Backup.Kind, _ payload: Data = Data(), session: UUID? = nil) throws {
        var hash = try begin(.init(kind: kind.rawValue, length: payload.count, session: session))
        hash.update(data: payload)
        try file.write(payload)
        try file.write(Data(hash.finalize()))
    }

    /// Copies what the recording holds now; batches added meanwhile are left out.
    func write(recording url: URL, session: UUID, source: SensorSource) throws {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var remaining = Int(try input.seekToEnd())
        try input.seek(toOffset: 0)
        var hash = try begin(.init(kind: Backup.Kind.recording.rawValue, length: remaining, session: session, source: source.rawValue))
        while remaining > 0 {
            try autoreleasepool {
                guard let piece = try input.read(upToCount: min(remaining, Backup.pieceSize)), !piece.isEmpty else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                hash.update(data: piece)
                try file.write(piece)
                remaining -= piece.count
            }
        }
        try file.write(Data(hash.finalize()))
    }
}

/// Reads a file that may come from anywhere: every length is checked against the file before memory is used,
/// and nothing in the file is ever used as a path.
final class BackupReader {
    private static let maximumHeader = 4_096
    private static let maximumDocument = 64 << 20

    private let handle: FileHandle
    private let size: UInt64
    private var offset: UInt64 = 0
    private var hash = SHA256()
    private var remaining = 0

    /// Opens at the first record.
    init(_ handle: FileHandle) throws {
        self.handle = handle
        size = try handle.seekToEnd()
        try rewind()
    }

    func rewind() throws {
        try handle.seek(toOffset: 0)
        offset = 0
        let start = Backup.magic.count
        guard size >= UInt64(start + 4) else { throw Self.unknownFile }
        guard try bytes(start) == Backup.magic else { throw Self.unknownFile }
        let version = try number()
        guard version <= Backup.formatVersion else {
            throw SwingError.corruptData("This backup was made by a newer version of Swingwright. Update the app, then restore it again.")
        }
        guard version > 0 else { throw Backup.damaged }
    }

    private static let unknownFile = SwingError.corruptData("This file is not a Swingwright backup.")

    /// Header of the next record. Its payload must be consumed before the next call.
    func next() throws -> Backup.Header {
        let length = Int(try number())
        guard length <= Self.maximumHeader else { throw Backup.damaged }
        let data = try bytes(length)
        guard let header = try? StoreJSON.decoder.decode(Backup.Header.self, from: data),
              header.length >= 0, UInt64(header.length) <= size - offset else { throw Backup.damaged }
        hash = SHA256()
        hash.update(data: data)
        remaining = header.length
        return header
    }

    /// The payload in pieces; throws after the last one when the checksum does not match.
    func payload(_ body: (Data) throws -> Void = { _ in }) throws {
        while remaining > 0 {
            try autoreleasepool {
                let piece = try bytes(min(remaining, Backup.pieceSize))
                remaining -= piece.count
                hash.update(data: piece)
                try body(piece)
            }
        }
        let expected = try bytes(SHA256.byteCount)
        guard expected == Data(hash.finalize()) else { throw Backup.damaged }
    }

    /// A payload that has to be in memory.
    func document() throws -> Data {
        guard remaining <= Self.maximumDocument else { throw Backup.damaged }
        var data = Data()
        try payload { data.append($0) }
        return data
    }

    func session(_ header: Backup.Header) throws -> SessionRecord {
        guard var record = try? StoreJSON.decoder.decode(SessionRecord.self, from: document()) else {
            throw SwingError.corruptData("A session in this backup cannot be read. If a newer version of Swingwright made it, update the app first.")
        }
        func isPlausible(_ date: Date) -> Bool { abs(date.timeIntervalSince1970) < 1e11 }
        guard record.id == header.session, isPlausible(record.startDate), record.endDate.map(isPlausible) ?? true,
              record.activeDuration.isFinite, record.swings.allSatisfy({ isPlausible($0.date) && $0.timeline.isOrdered }),
              Set(record.swings.map(\.id)).count == record.swings.count else { throw Backup.damaged }
        for i in record.swings.indices {
            record.swings[i].sessionID = record.id
            // Decoding does not check the indices that drawing relies on.
            record.swings[i].path = record.swings[i].path.flatMap { PathSketch(x: $0.x, y: $0.y, top: $0.top, impact: $0.impact) }
            record.swings[i].hipTurn = record.swings[i].hipTurn.flatMap { HipTurnCurve(degrees: $0.degrees) }
        }
        return record
    }

    /// Reads everything once, so that a damaged file is refused before anything is added.
    func validate() throws {
        while true {
            try Task.checkCancellation()
            let header = try next()
            switch Backup.Kind(rawValue: header.kind) {
            case .session: _ = try session(header)
            case .recording:
                guard header.session != nil, header.source.flatMap(SensorSource.init) != nil else { throw Backup.damaged }
                try payload()
            case .end:
                try payload()
                guard offset == size else { throw Backup.damaged }
                return
            default: try payload()
            }
        }
    }

    private func number() throws -> UInt32 {
        try bytes(4).enumerated().reduce(0) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) }
    }

    private func bytes(_ count: Int) throws -> Data {
        guard UInt64(count) <= size - offset else { throw Backup.damaged }
        var data = Data()
        while data.count < count {
            guard let piece = try handle.read(upToCount: count - data.count), !piece.isEmpty else { throw Backup.damaged }
            data.append(piece)
        }
        offset += UInt64(count)
        return data
    }
}

extension SessionRecord {
    /// Ends a session that was cut off, at the last moment known to be part of it.
    mutating func closeIfInterrupted() {
        guard endDate == nil else { return }
        endDate = max(swings.last?.date ?? startDate, startDate.addingTimeInterval(activeDuration))
    }
}
