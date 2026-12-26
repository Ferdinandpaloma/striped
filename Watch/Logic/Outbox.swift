import Foundation
import SwingCore

/// Delivery bookkeeping for batches that are on disk but not yet acknowledged. Pure; no I/O.
struct OutboxLedger: Sendable {
    struct Key: Hashable, Sendable, Comparable {
        var sessionID: UUID
        var sequence: Int
        static func < (a: Key, b: Key) -> Bool { a.sequence < b.sequence }
    }

    struct Configuration: Sendable {
        /// Small, so batches reach the iPhone in order and a failure affects few of them.
        var maxInFlight = 3
        /// A live message without a reply for this long counts as failed.
        var replyTimeout: TimeInterval = 10
        var initialRetryDelay: TimeInterval = 1
        var maxRetryDelay: TimeInterval = 20
        /// Without any acknowledgement for this long, waiting batches move to a file transfer.
        var bundleDelay: TimeInterval = 120
        /// The same once the iPhone refused a batch: it is reachable but wants the data as a file. The short wait
        /// covers a session it is only just adopting, and avoids one tiny file per batch.
        var refusalBundleDelay: TimeInterval = 15
    }

    let configuration: Configuration
    /// Oldest first.
    private var waiting: [(key: Key, since: Date)] = []
    private var inFlight: [Key: (sentAt: Date, since: Date)] = [:]
    private var retryAfter = Date.distantPast
    private var retryDelay: TimeInterval
    private var lastAcknowledgement = Date.distantPast
    private var wasRefused = false

    init(configuration: Configuration = .init()) {
        self.configuration = configuration
        retryDelay = configuration.initialRetryDelay
    }

    var count: Int { waiting.count + inFlight.count }
    func count(for session: UUID) -> Int {
        waiting.count { $0.key.sessionID == session } + inFlight.keys.count { $0.sessionID == session }
    }

    mutating func add(_ key: Key, at now: Date) { waiting.append((key, now)) }

    /// Batches to send now, marked as in flight.
    mutating func nextToSend(at now: Date) -> [Key] {
        for key in inFlight.filter({ now.timeIntervalSince($0.value.sentAt) > configuration.replyTimeout }).keys.sorted() {
            fail(key, at: now)
        }
        guard now >= retryAfter else { return [] }
        let batch = waiting.prefix(max(0, configuration.maxInFlight - inFlight.count))
        waiting.removeFirst(batch.count)
        for item in batch { inFlight[item.key] = (now, item.since) }
        return batch.map(\.key)
    }

    mutating func acknowledge(_ key: Key, at now: Date) {
        inFlight[key] = nil
        waiting.removeAll { $0.key == key } // a reply can arrive after its timeout
        lastAcknowledgement = now
        wasRefused = false
        retryAfter = .distantPast
        retryDelay = configuration.initialRetryDelay
    }

    mutating func fail(_ key: Key, at now: Date) {
        guard let item = inFlight.removeValue(forKey: key) else { return }
        let index = waiting.firstIndex { $0.since > item.since || ($0.since == item.since && $0.key > key) } ?? waiting.endIndex
        waiting.insert((key, item.since), at: index)
        guard now >= retryAfter else { return } // several failures at once back off only once
        retryAfter = now.addingTimeInterval(retryDelay)
        retryDelay = min(configuration.maxRetryDelay, retryDelay * 2)
    }

    /// The iPhone answered but did not accept the batch.
    mutating func refuse(_ key: Key, at now: Date) {
        wasRefused = true
        fail(key, at: now)
    }

    /// The link is back, so waiting out the backoff makes no sense.
    mutating func connectionRestored() {
        retryAfter = .distantPast
        retryDelay = configuration.initialRetryDelay
    }

    func shouldBundle(at now: Date) -> Bool {
        guard let oldest = waiting.first?.since else { return false }
        let delay = wasRefused ? configuration.refusalBundleDelay : configuration.bundleDelay
        return now.timeIntervalSince(max(oldest, lastAcknowledgement)) > delay
    }

    /// Removes a session's batches from live delivery, in order. In-flight ones are included because
    /// their fate is unknown; the iPhone drops duplicates.
    mutating func take(session: UUID) -> [Key] {
        let keys = waiting.map(\.key).filter { $0.sessionID == session } + inFlight.keys.filter { $0.sessionID == session }
        waiting.removeAll { $0.key.sessionID == session }
        inFlight = inFlight.filter { $0.key.sessionID != session }
        return keys.sorted()
    }
}

/// Commands that could not be delivered, kept until the iPhone is reachable.
struct CommandQueue: Sendable, Equatable {
    private(set) var commands: [LinkMessage] = []

    mutating func add(_ message: LinkMessage) {
        switch message {
        case .start, .missedSwing:
            commands.append(message)
        case .pause(let id), .resume(let id):
            removeToggles(id)
            commands.append(message)
        case .stop(let id):
            removeToggles(id)
            let startIndex = commands.firstIndex { if case .start(let c) = $0 { c.sessionID == id } else { false } }
            // The iPhone never heard of this session; its recording arrives as a file instead.
            if let startIndex { commands.remove(at: startIndex) } else { commands.append(message) }
        case .club, .status, .clockPing, .clockPong, .swing:
            break // stale by the time they could be delivered
        }
    }

    mutating func drain() -> [LinkMessage] {
        defer { commands = [] }
        return commands
    }

    private mutating func removeToggles(_ id: UUID) {
        commands.removeAll {
            switch $0 {
            case .pause(let other), .resume(let other): other == id
            default: false
            }
        }
    }
}

/// What the outbox needs from WatchConnectivity.
protocol BatchTransport: Sendable {
    var isReachable: Bool { get }
    /// Must hand messages to the system in call order. `completion` receives nil on failure.
    func send(_ data: Data, completion: @escaping @Sendable (Data?) -> Void)
    /// False when a transfer cannot be queued now.
    func transfer(_ file: URL, sessionID: UUID, config: Data) -> Bool
    /// Names of files the system is still transferring, including from earlier launches.
    func transferringFileNames() -> Set<String>
}

/// Durable queue between the recorder and the iPhone. Every batch is on disk before it is sent, and
/// leaves the disk only after the iPhone acknowledged it or the file transfer holding it completed.
actor Outbox {
    static let acknowledgement = Data([1])
    private static let batchExtension = "batch"
    private static let bundleExtension = "bundle"
    private static let configName = "config.json"
    private static let maxBatchesPerBundle = 600
    /// Recordings that could not be delivered for this long are dropped, so they cannot fill the watch.
    static let maximumAge: TimeInterval = 30 * 24 * 3600

    private let root: URL
    private let transport: any BatchTransport
    private var ledger: OutboxLedger
    private var transferring: Set<String> = []
    private let onPendingChange: @Sendable (Int) -> Void
    private var lastReported = -1
    /// Sessions still being recorded; their folder stays even while empty.
    private var openSessions: Set<UUID> = []
    private var bundleCount: Int?

    init(directory: URL, transport: any BatchTransport, configuration: OutboxLedger.Configuration = .init(),
         onPendingChange: @escaping @Sendable (Int) -> Void) {
        root = directory
        self.transport = transport
        ledger = OutboxLedger(configuration: configuration)
        self.onPendingChange = onPendingChange
    }

    /// Batches waiting for live delivery plus files waiting for transfer.
    var pendingCount: Int {
        let files = bundleCount ?? bundles().count
        bundleCount = files
        return ledger.count + files
    }

    func open(_ config: WatchSessionConfig) throws {
        let folder = folder(config.sessionID)
        openSessions.insert(config.sessionID)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(config).write(to: folder.appending(path: Self.configName), options: .atomic)
    }

    func enqueue(_ batch: MotionBatch) throws {
        let key = OutboxLedger.Key(sessionID: batch.sessionID, sequence: batch.sequence)
        try MotionCodec.encode(batch).write(to: url(key), options: .atomic)
        ledger.add(key, at: Date())
        pump()
    }

    func connectionRestored() {
        ledger.connectionRestored()
        pump()
        transferBundles()
    }

    /// Sends what can be sent now. Called for every new batch and after every reply.
    func pump() {
        let now = Date()
        if transport.isReachable {
            for key in ledger.nextToSend(at: now) {
                guard let data = try? Data(contentsOf: url(key)) else {
                    ledger.acknowledge(key, at: now) // nothing left to deliver
                    continue
                }
                transport.send(Data([1]) + data) { [weak self] reply in
                    Task { await self?.finished(key, reply: reply) }
                }
            }
        }
        if ledger.shouldBundle(at: now) {
            for session in sessionFolders() { bundle(session) }
            transferBundles()
        }
        reportPending()
    }

    private func finished(_ key: OutboxLedger.Key, reply: Data?) {
        switch reply {
        case Self.acknowledgement:
            ledger.acknowledge(key, at: Date())
            try? FileManager.default.removeItem(at: url(key))
        case nil: ledger.fail(key, at: Date())
        default: ledger.refuse(key, at: Date())
        }
        pump()
    }

    /// Gives live delivery a moment to finish, then hands the rest to a file transfer.
    func close(_ session: UUID, keepUndelivered: Bool, grace: TimeInterval = 5) async {
        let deadline = Date().addingTimeInterval(grace)
        while ledger.count(for: session) > 0, transport.isReachable, Date() < deadline {
            pump()
            try? await Task.sleep(for: .milliseconds(100))
        }
        openSessions.remove(session)
        if keepUndelivered {
            bundle(session)
            transferBundles()
        } else {
            _ = ledger.take(session: session)
            try? FileManager.default.removeItem(at: folder(session))
            bundleCount = nil
        }
        removeIfEmpty(session)
        reportPending()
    }

    /// Queues everything left behind by earlier launches.
    func recoverLeftovers(excluding active: UUID?) {
        for session in sessionFolders() where session != active && ledger.count(for: session) == 0 {
            let config = config(session)
            if config?.isCalibration == true || config.map({ Date().timeIntervalSince($0.startDate) > Self.maximumAge }) == true {
                try? FileManager.default.removeItem(at: folder(session))
                bundleCount = nil
                continue
            }
            bundle(session)
            removeIfEmpty(session)
        }
        transferBundles()
        reportPending()
    }

    /// Puts the batches a crashed session had on disk back into live delivery. Call after `open`.
    func resume(_ session: UUID) {
        guard ledger.count(for: session) == 0 else { return }
        for sequence in storedSequences(session) { ledger.add(.init(sessionID: session, sequence: sequence), at: Date()) }
        pump()
    }

    func transferFinished(fileName: String, succeeded: Bool) {
        transferring.remove(fileName)
        if succeeded, let file = bundles().first(where: { $0.lastPathComponent == fileName }) {
            try? FileManager.default.removeItem(at: file)
            bundleCount = nil
            if let session = UUID(uuidString: file.deletingLastPathComponent().lastPathComponent) { removeIfEmpty(session) }
        }
        if !succeeded {
            Task {
                try? await Task.sleep(for: .seconds(60))
                transferBundles()
            }
        }
        reportPending()
    }

    func transferBundles() {
        let active = transferring.union(transport.transferringFileNames())
        for file in bundles() where !active.contains(file.lastPathComponent) {
            let folder = file.deletingLastPathComponent()
            guard let session = UUID(uuidString: folder.lastPathComponent),
                  let config = try? Data(contentsOf: folder.appending(path: Self.configName)) else { continue }
            if transport.transfer(file, sessionID: session, config: config) { transferring.insert(file.lastPathComponent) }
        }
    }

    // MARK: Disk

    private func folder(_ session: UUID) -> URL { root.appending(path: session.uuidString, directoryHint: .isDirectory) }
    private func url(_ key: OutboxLedger.Key) -> URL {
        folder(key.sessionID).appending(path: String(format: "%010d", key.sequence)).appendingPathExtension(Self.batchExtension)
    }

    private func config(_ session: UUID) -> WatchSessionConfig? {
        (try? Data(contentsOf: folder(session).appending(path: Self.configName)))
            .flatMap { try? JSONDecoder().decode(WatchSessionConfig.self, from: $0) }
    }

    private func contents(_ folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func sessionFolders() -> [UUID] { contents(root).compactMap { UUID(uuidString: $0.lastPathComponent) } }

    private func bundles() -> [URL] {
        sessionFolders().flatMap { contents(folder($0)).filter { $0.pathExtension == Self.bundleExtension } }
    }

    private func storedSequences(_ session: UUID) -> [Int] {
        contents(folder(session)).filter { $0.pathExtension == Self.batchExtension }
            .compactMap { Int($0.deletingPathExtension().lastPathComponent) }
    }

    /// Concatenates a session's stored batches. The single files go only once the bundle is on disk.
    private func bundle(_ session: UUID) {
        _ = ledger.take(session: session)
        let files = storedSequences(session).map { url(.init(sessionID: session, sequence: $0)) }
        for start in stride(from: 0, to: files.count, by: Self.maxBatchesPerBundle) {
            let group = files[start..<min(files.count, start + Self.maxBatchesPerBundle)]
            var data = Data(), included: [URL] = []
            for file in group {
                guard let part = try? Data(contentsOf: file) else { continue } // unreadable now, kept for later
                data.append(part)
                included.append(file)
            }
            guard !included.isEmpty else { continue }
            let target = folder(session).appending(path: UUID().uuidString).appendingPathExtension(Self.bundleExtension)
            do {
                try data.write(to: target, options: .atomic)
                bundleCount = nil
                for file in included { try? FileManager.default.removeItem(at: file) }
            } catch {
                return // the single files stay and are retried at the next opportunity
            }
        }
    }

    private func removeIfEmpty(_ session: UUID) {
        guard !openSessions.contains(session) else { return }
        let folder = folder(session)
        if contents(folder).allSatisfy({ $0.lastPathComponent == Self.configName }) {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func reportPending() {
        let count = pendingCount
        guard count != lastReported else { return }
        lastReported = count
        onPendingChange(count)
    }
}
