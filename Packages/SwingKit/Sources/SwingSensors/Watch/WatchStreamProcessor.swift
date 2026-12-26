import Foundation
import SwingCore

/// Turns watch batches for one session into an ordered live stream on the iPhone clock.
struct WatchStreamProcessor: Sendable {
    struct Output: Sendable {
        var live: [MotionBatch] = []
        /// Mapped, but too old for the live stream; import these instead.
        var late: [MotionBatch] = []
        static func += (a: inout Output, b: Output) { a.live += b.live; a.late += b.late }
    }

    /// How long to wait for the first clock exchange before using wall clocks.
    static let clockWait: TimeInterval = 2

    private(set) var link: WatchLinkRecord
    private let reordering: BatchReorderer.Configuration
    private var reorderer: BatchReorderer
    private var mapper = MonotonicClockMapper()
    private var waitingForClock: [MotionBatch] = []
    private var firstWait: TimeInterval?
    private(set) var clockOffset = ClockOffset(offset: 0, uncertainty: 1)
    private(set) var lastArrival: TimeInterval?
    private(set) var observedRate: Double?

    init(link: WatchLinkRecord, reordering: BatchReorderer.Configuration = .init()) {
        self.link = link
        self.reordering = reordering
        reorderer = BatchReorderer(configuration: reordering)
    }

    var isWaitingForClock: Bool { !waitingForClock.isEmpty }

    mutating func updateClock(_ clock: ClockSynchronizer, now: TimeInterval) -> Output {
        link.clock = clock
        return emit([], now: now)
    }

    /// The clocks moved apart: the iPhone or the watch slept, or a clock was set. Waits for a new exchange.
    mutating func clockStepped(phoneWallOffset: TimeInterval) {
        link.clock.reset()
        link.phoneWallOffset = phoneWallOffset
        firstWait = nil
    }

    /// Another watch continues the session: nothing about the old one's clock or numbering applies.
    mutating func watchChanged(phoneWallOffset: TimeInterval, now: TimeInterval) -> Output {
        let output = flush(now: now)
        clockStepped(phoneWallOffset: phoneWallOffset)
        link.coverage = TimeCoverage()
        reorderer = BatchReorderer(configuration: reordering)
        mapper.deviceClockRestarted()
        observedRate = nil
        return output
    }

    mutating func receive(_ batch: MotionBatch, now: TimeInterval) -> Output {
        lastArrival = now
        guard !link.coverage.contains(batch) else {
            // Keeps the sequence moving for empty batches; repeats fall behind and are dropped here.
            return batch.samples.isEmpty ? emit(reorderer.insert(batch, now: now).ready, now: now) : Output()
        }
        link.coverage.insert(batch)
        if let a = batch.samples.first, let b = batch.samples.last, b.timestamp > a.timestamp {
            let rate = Double(batch.samples.count - 1) / (b.timestamp - a.timestamp)
            observedRate = observedRate.map { $0 + 0.3 * (rate - $0) } ?? rate
        }
        let (ready, late) = reorderer.insert(batch, now: now)
        var output = emit(ready, now: now)
        if let late { output.late.append(link.map(late)) }
        return output
    }

    mutating func tick(now: TimeInterval) -> Output { emit(reorderer.expire(now: now), now: now) }

    /// Releases everything held, for the end of a session.
    mutating func flush(now: TimeInterval) -> Output { emit(reorderer.drainAll(), now: now, force: true) }

    /// Offline recordings: skips what already arrived live.
    mutating func importing(_ batches: [MotionBatch]) -> [MotionBatch] { link.importing(batches) }

    private mutating func emit(_ batches: [MotionBatch], now: TimeInterval, force: Bool = false) -> Output {
        waitingForClock += batches.filter { !$0.samples.isEmpty }
        guard !waitingForClock.isEmpty else { return Output() }
        let since = firstWait ?? now
        firstWait = since
        guard link.clock.isSynchronized || force || now - since >= Self.clockWait else { return Output() }
        var output = Output()
        for batch in waitingForClock {
            var mapped = batch
            for i in mapped.samples.indices {
                let t = mapped.samples[i].timestamp
                if i == 0 { clockOffset = link.offset(at: t, wallClockOffset: batch.wallClockOffset, arrival: now) }
                mapped.samples[i].timestamp = mapper.map(t, offset: clockOffset.offset)
            }
            output.live.append(mapped)
        }
        waitingForClock = []
        // Honest about a correction that is still being blended in.
        clockOffset.uncertainty += mapper.error(from: clockOffset.offset)
        return output
    }
}

/// What must be remembered about a watch session to place data that arrives later, even after a relaunch.
struct WatchLinkRecord: Codable, Sendable, Hashable {
    var config: WatchSessionConfig
    var clock = ClockSynchronizer()
    /// iPhone wall clock minus monotonic time during the session.
    var phoneWallOffset: TimeInterval
    var coverage = TimeCoverage()
    var discardsLateData: Bool { config.isCalibration }

    /// Wall clocks on network time never disagree with an exchange by this much.
    private static let clockRestart: TimeInterval = 1
    /// Exchanges this close to the data are trusted over the wall clock.
    private static let recentExchange: TimeInterval = 120

    /// The tighter of measured synchronization and wall-clock alignment. Exchanges from before the watch slept or
    /// restarted look precise but are wrong, which only the wall clock can show.
    func offset(at time: TimeInterval, wallClockOffset: TimeInterval?, arrival: TimeInterval? = nil) -> ClockOffset {
        let measured = clock.offset(at: time)
        let wall = wallClockOffset.map { ClockSynchronizer.wallClockFallback(deviceWallOffset: $0, phoneWallOffset: phoneWallOffset) }
        if let measured, let wall, abs(measured.offset - wall.offset) > Self.clockRestart,
           clock.distance(to: time) > Self.recentExchange { return wall }
        if let best = [measured, wall].compactMap({ $0 }).min(by: { $0.uncertainty < $1.uncertainty }) { return best }
        // Neither exists: assume the data just arrived.
        return ClockOffset(offset: (arrival ?? uptime()) - time, uncertainty: 1)
    }

    func map(_ batch: MotionBatch) -> MotionBatch {
        guard let first = batch.samples.first else { return batch }
        let offset = offset(at: first.timestamp, wallClockOffset: batch.wallClockOffset).offset
        var mapped = batch
        for i in mapped.samples.indices { mapped.samples[i].timestamp += offset }
        return mapped
    }

    mutating func importing(_ batches: [MotionBatch]) -> [MotionBatch] {
        var result: [MotionBatch] = []
        for batch in batches where batch.sessionID == config.sessionID && !coverage.contains(batch) {
            coverage.insert(batch)
            result.append(map(batch))
        }
        return result
    }
}
