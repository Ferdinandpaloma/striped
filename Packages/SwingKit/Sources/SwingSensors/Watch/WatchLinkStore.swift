import Foundation
import SwingCore

/// On-disk state for watch data that outlives one launch: undelivered recordings and per-session clock records.
struct WatchLinkStore: Sendable {
    static let maximumRecords = 40

    let directory: URL
    private var inbox: URL { directory.appending(path: "Inbox") }
    private var recordsURL: URL { directory.appending(path: "sessions.json") }

    init(directory: URL = .applicationSupportDirectory.appending(path: "WatchLink")) { self.directory = directory }

    struct Delivery: Sendable {
        var config: WatchSessionConfig
        var batches: [MotionBatch]
        var files: [URL]
    }

    /// Takes a copy of a received file. Must finish before the WatchConnectivity callback returns.
    func receive(file: URL, config: WatchSessionConfig) throws {
        try enqueue(config: config) { try FileManager.default.copyItem(at: file, to: $0) }
    }

    func enqueue(_ batches: [MotionBatch], config: WatchSessionConfig) throws {
        guard !batches.isEmpty else { return }
        let data = try batches.reduce(into: Data()) { $0 += try MotionCodec.encode($1) }
        try enqueue(config: config) { try data.write(to: $0, options: .atomic) }
    }

    /// The config goes last: a recording without one is an interrupted write.
    private func enqueue(config: WatchSessionConfig, write: (URL) throws -> Void) throws {
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let base = inbox.appending(path: UUID().uuidString)
        try write(base.appendingPathExtension("swb"))
        try JSONEncoder().encode(config).write(to: base.appendingPathExtension("json"), options: .atomic)
    }

    /// Waiting recordings grouped by session, batches in time order. Unreadable entries are removed.
    func deliveries(excluding busy: Set<URL> = []) -> [Delivery] {
        let files = (try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)) ?? []
        var grouped: [UUID: Delivery] = [:]
        for file in files where file.pathExtension == "json" && !busy.contains(file.standardizedFileURL) {
            let recording = file.deletingPathExtension().appendingPathExtension("swb")
            guard let config = try? JSONDecoder().decode(WatchSessionConfig.self, from: Data(contentsOf: file)),
                  let data = try? Data(contentsOf: recording) else { remove([file, recording]); continue }
            var delivery = grouped[config.sessionID] ?? Delivery(config: config, batches: [], files: [])
            delivery.batches += MotionCodec.decodeAll(data).filter { $0.sessionID == config.sessionID }
            delivery.files += [recording, file]
            grouped[config.sessionID] = delivery
        }
        return grouped.values.map {
            var d = $0
            d.batches.sort { ($0.samples.first?.timestamp ?? 0) < ($1.samples.first?.timestamp ?? 0) }
            return d
        }.sorted { $0.config.startDate < $1.config.startDate }
    }

    /// Recordings not imported yet.
    var waitingFiles: Int {
        ((try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)) ?? [])
            .count { $0.pathExtension == "json" }
    }

    func remove(_ files: [URL]) { for file in files { try? FileManager.default.removeItem(at: file) } }

    func loadRecords() -> [UUID: WatchLinkRecord] {
        guard let data = try? Data(contentsOf: recordsURL),
              let list = try? JSONDecoder().decode([Readable].self, from: data) else { return [:] }
        return Dictionary(list.compactMap(\.record).map { ($0.config.sessionID, $0) }) { $1 }
    }

    /// One unreadable record must not cost the others.
    private struct Readable: Decodable {
        var record: WatchLinkRecord?
        init(from decoder: any Decoder) { record = try? WatchLinkRecord(from: decoder) }
    }

    /// Keeps only recent sessions.
    func save(_ records: [UUID: WatchLinkRecord]) {
        let recent = records.values.sorted { $0.config.startDate > $1.config.startDate }.prefix(Self.maximumRecords)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(Array(recent)).write(to: recordsURL, options: .atomic)
    }
}

/// Remote events for the controller, held briefly while nobody is listening (for example, when a watch
/// message launches the app in the background).
final class RemoteEventRelay: @unchecked Sendable {
    /// A start command older than this no longer reflects what the golfer is doing.
    static let staleAfter: TimeInterval = 30

    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<RemoteSessionEvent>.Continuation] = [:]
    private var waiting: [(time: TimeInterval, event: RemoteSessionEvent)] = []

    var hasSubscribers: Bool { lock.withLock { !continuations.isEmpty } }

    func stream(now: TimeInterval = uptime()) -> AsyncStream<RemoteSessionEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<RemoteSessionEvent>.makeStream()
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            self.lock.withLock { self.continuations[id] = nil }
        }
        lock.withLock {
            for item in waiting where now - item.time < Self.staleAfter { continuation.yield(item.event) }
            waiting = []
            continuations[id] = continuation
        }
        return stream
    }

    func send(_ event: RemoteSessionEvent, now: TimeInterval = uptime()) {
        lock.withLock {
            if continuations.isEmpty {
                waiting = waiting.filter { now - $0.time < Self.staleAfter } + [(now, event)]
            } else {
                for c in continuations.values { c.yield(event) }
            }
        }
    }
}
