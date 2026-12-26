import Foundation
import SwingCore

/// Turns ordered per-sensor batches into analyzed swings. Tolerates missing sensors, gaps and latency.
///
/// The best available source detects swings; every other stream only contributes metrics. After a
/// detection the pipeline waits (in stream time) for slower sensors before analyzing.
public actor SwingPipeline {
    public struct Configuration: Sendable {
        public var preRoll: TimeInterval = 1
        public var postRoll: TimeInterval = 0.5
        /// Extra stream time to wait for lagging sensors.
        public var maxSensorLag: TimeInterval = 1.5
        public var bufferDuration: TimeInterval = 40
        /// A higher-priority source silent for this long hands detection to the next one.
        public var failoverDelay: TimeInterval = 3
        /// Two detections whose impacts are closer than this are the same swing.
        public var minimumSwingSpacing: TimeInterval = 1.5
        /// Longest wait for a swing in progress to finish before a new club applies.
        public var clubChangeDelay: TimeInterval = 4
        public init() {}
    }

    /// Highest priority first. Headphones never detect: head motion alone cannot identify a swing.
    static let detectionPriority: [SensorSource] = [.watch, .externalLeadArm, .externalTrailArm, .phone]

    private let analyzer: any SwingAnalyzing
    private let configuration: Configuration
    private let sessionID: UUID
    private var context: AnalysisContext
    /// Clubs in use from a moment on, oldest first. The first one also covers everything before it.
    private var clubs: [(from: TimeInterval, club: Club)]
    private var detectors: [SensorSource: (club: Club, detector: any SwingDetecting)] = [:]
    private var buffers: [SensorSource: [MotionSample]] = [:]
    private var pending: [(swing: DetectedSwing, club: Club)] = []
    /// One entry per swing of the session, so data delivered again much later adds nothing.
    private var accepted: [(impact: TimeInterval, rank: Int)] = []
    private var swingCount = 0
    private let anchorDate: Date
    private var anchorTime: TimeInterval?
    private var isSimulated = false
    /// True when samples arrived too late for live analysis; the session should be reanalyzed from raw data.
    public private(set) var hasLateData = false
    private var events: [DetectionEvent] = []

    public init(sessionID: UUID, analyzer: any SwingAnalyzing, context: AnalysisContext, anchorDate: Date,
                anchorTime: TimeInterval? = nil, clubs: [(from: TimeInterval, club: Club)] = [], configuration: Configuration = .init()) {
        self.clubs = clubs.isEmpty ? [(-.infinity, context.club)] : clubs
        self.sessionID = sessionID
        self.analyzer = analyzer
        self.context = context
        self.anchorDate = anchorDate
        self.anchorTime = anchorTime
        self.configuration = configuration
    }

    public func setClockOffset(_ offset: ClockOffset, for source: SensorSource) {
        context.clockOffsets[source] = offset
    }

    /// Applies to swings that begin after `time`, on the iPhone clock. nil means after the data received so far.
    /// Sensors deliver late, so swings made just before the change may still be on their way.
    public func setClub(_ club: Club, at time: TimeInterval? = nil) {
        guard club != clubs.last?.club else { return }
        clubs.append((time ?? newestTime, club))
    }

    private func club(at time: TimeInterval) -> (from: TimeInterval, club: Club) {
        clubs.last { $0.from <= time } ?? clubs[0]
    }

    /// The detector for the club in use at `time`. A swing in progress is finished with the club it began with.
    /// Returns what the detector it replaces still had to say.
    private func prepareDetector(_ source: SensorSource, at time: TimeInterval) -> [DetectionEvent] {
        let current = club(at: time)
        if let existing = detectors[source] {
            guard existing.club != current.club else { return [] }
            let phase = existing.detector.currentPhase
            guard phase == nil || phase == .address || time - current.from > configuration.clubChangeDelay else { return [] }
        }
        let rest = detectors[source]?.detector.takeEvents() ?? []
        detectors[source] = (current.club, analyzer.makeDetector(source: source, club: current.club, settings: context.settings))
        return rest
    }

    /// Phase in progress on the active detection source.
    public var currentPhase: SwingPhase? { activeDetectionSource.flatMap { detectors[$0]?.detector.currentPhase } }

    /// Detector decisions since the last call, in the order they were made.
    public func takeEvents() -> [DetectionEvent] {
        defer { events = [] }
        return events
    }

    /// Drops in-progress detection, for example across a pause.
    public func interrupt() -> [SwingRecord] {
        let finished = flush()
        for key in detectors.keys { detectors[key]?.detector.reset() }
        return finished
    }

    public func ingest(_ batch: MotionBatch) -> [SwingRecord] {
        isSimulated = isSimulated || batch.isSimulated
        let source = batch.source
        var last = buffers[source]?.last?.timestamp ?? -.infinity
        // Far behind what this sensor sent before: its clock was corrected, or an old backlog arrived. Waiting for
        // it to catch up would mean ignoring the sensor until then.
        if let newest = batch.samples.last(where: { $0.timestamp.isFinite })?.timestamp, newest < last - configuration.bufferDuration {
            buffers[source] = nil
            detectors[source] = nil
            last = -.infinity
            hasLateData = true
        }
        var accepted: [MotionSample] = []
        accepted.reserveCapacity(batch.samples.count)
        for sample in batch.samples {
            guard sample.timestamp.isFinite, sample.timestamp > last else { continue }
            accepted.append(sample)
            last = sample.timestamp
        }
        if accepted.count < batch.samples.count { hasLateData = true }
        guard let newest = accepted.last?.timestamp else { return [] }
        if anchorTime == nil { anchorTime = accepted[0].timestamp }

        buffers[source, default: []].append(contentsOf: accepted)
        trim(source, before: newest - configuration.bufferDuration)

        if Self.detectionPriority.contains(source) {
            var decisions: [DetectionEvent] = []
            for sample in accepted {
                if clubs.count > 1 || detectors[source] == nil { decisions += prepareDetector(source, at: sample.timestamp) }
                if let swing = detectors[source]?.detector.process(sample) { accept(swing) }
            }
            decisions += detectors[source]?.detector.takeEvents() ?? []
            // Only the source in charge explains why a swing was or was not counted.
            if source == activeDetectionSource { events += decisions }
        }
        return analyzeReady(force: false)
    }

    /// Analyzes everything pending without waiting for more data.
    public func flush() -> [SwingRecord] { analyzeReady(force: true) }

    private var newestTime: TimeInterval { buffers.values.compactMap { $0.last?.timestamp }.max() ?? -.infinity }

    private var activeDetectionSource: SensorSource? {
        let now = newestTime
        return Self.detectionPriority.first {
            guard let last = buffers[$0]?.last?.timestamp else { return false }
            return now - last < configuration.failoverDelay
        }
    }

    private func accept(_ swing: DetectedSwing) {
        guard let rank = Self.detectionPriority.firstIndex(of: swing.source) else { return }
        let now = newestTime
        // Leave detection to a better source that is keeping up.
        let hasBetterSource = Self.detectionPriority[..<rank].contains {
            guard let last = buffers[$0]?.last?.timestamp else { return false }
            return now - last < configuration.failoverDelay
        }
        guard !hasBetterSource else { return }
        let impact = swing.timeline.impact
        if let same = accepted.first(where: { abs($0.impact - impact) < configuration.minimumSwingSpacing }) {
            // A better source caught up after a fallback already reported this swing.
            if rank < same.rank { hasLateData = true }
            return
        }
        // A backlog is analyzed now with what is buffered, then again with everything when the session ends.
        if now - swing.timeline.finish > configuration.failoverDelay { hasLateData = true }
        events.append(DetectionEvent(time: impact, source: swing.source, kind: .detected, value: swing.confidence))
        accepted.append((impact, rank))
        pending.append((swing, club(at: swing.timeline.takeaway).club))
    }

    private func trim(_ source: SensorSource, before cutoff: TimeInterval) {
        guard let buffer = buffers[source], let first = buffer.first,
              first.timestamp < cutoff - 10 else { return } // trim in 10 s chunks to amortize the copy
        buffers[source] = Array(buffer.drop { $0.timestamp < cutoff })
    }

    private func analyzeReady(force: Bool) -> [SwingRecord] {
        var output: [SwingRecord] = []
        while let (swing, club) = pending.first {
            let needed = swing.timeline.finish + configuration.postRoll
            let everyoneArrived = buffers.values.allSatisfy { ($0.last?.timestamp ?? -.infinity) >= needed }
            guard force || everyoneArrived || newestTime >= needed + configuration.maxSensorLag else { break }
            pending.removeFirst()
            let capture = MotionCapture(streams: buffers)
                .clipped(to: (swing.timeline.address - configuration.preRoll)...needed)
            var swingContext = context
            swingContext.club = club
            let analysis = analyzer.analyze(swing, capture: capture, context: swingContext)
            swingCount += 1
            output.append(SwingRecord(
                sessionID: sessionID, index: swingCount,
                date: anchorDate.addingTimeInterval(swing.timeline.impact - (anchorTime ?? swing.timeline.impact)),
                club: club, timeline: swing.timeline, metrics: analysis.metrics, quality: analysis.quality,
                confidence: analysis.confidence, isSimulated: isSimulated, path: analysis.path, hipTurn: analysis.hipTurn))
        }
        return output
    }

    /// What a replayed recording contained.
    struct Replay: Sendable {
        var swings: [SwingRecord] = []
        var events: [DetectionEvent] = []
        var sources: Set<SensorSource> = []
        /// First and last sample; nil for an empty recording.
        var times: ClosedRange<TimeInterval>?
    }

    private static let replayStep = 0.5
    /// A whole number of steps, so that where a recording is cut does not change the result.
    private static let replayWindow = 60.0

    /// Replays a stored recording through a fresh pipeline in time order. Reads a minute at a time, because a long
    /// session is hundreds of megabytes. `clubs` lists club changes during the session; empty means `context.club` throughout.
    static func reanalyze(sessionID: UUID, in store: any SessionStoring, analyzer: any SwingAnalyzing, context: AnalysisContext,
                          startDate: Date, isSimulated: Bool, clubs: [(from: TimeInterval, club: Club)] = []) async throws -> Replay {
        var replay = Replay()
        guard let start = try await store.nextRawTime(sessionID: sessionID, from: -.infinity) else { return replay }
        let pipeline = SwingPipeline(sessionID: sessionID, analyzer: analyzer, context: context,
                                     anchorDate: startDate, anchorTime: start, clubs: clubs)
        var next: TimeInterval? = start
        while let from = next {
            let end = start + (((from - start) / replayWindow).rounded(.down) + 1) * replayWindow
            let through = max(from, end.nextDown)
            let capture = try await store.rawCapture(sessionID: sessionID, in: from...through)
            await pipeline.replay(capture, from: start, isSimulated: isSimulated, into: &replay)
            next = try await store.nextRawTime(sessionID: sessionID, from: through.nextUp)
        }
        await pipeline.finish(&replay)
        return replay
    }

    /// The same for a capture that is already in memory.
    public static func reanalyze(_ capture: MotionCapture, sessionID: UUID, analyzer: any SwingAnalyzing,
                                 context: AnalysisContext, startDate: Date, isSimulated: Bool,
                                 clubs: [(from: TimeInterval, club: Club)] = []) async -> (swings: [SwingRecord], events: [DetectionEvent]) {
        guard let start = capture.streams.values.compactMap({ $0.first?.timestamp }).min() else { return ([], []) }
        let pipeline = SwingPipeline(sessionID: sessionID, analyzer: analyzer, context: context,
                                     anchorDate: startDate, anchorTime: start, clubs: clubs)
        var replay = Replay()
        await pipeline.replay(capture, from: start, isSimulated: isSimulated, into: &replay)
        await pipeline.finish(&replay)
        return (replay.swings, replay.events)
    }

    /// Feeds the sensors side by side in steps counted from `start`, the beginning of the recording.
    private func replay(_ capture: MotionCapture, from start: TimeInterval, isSimulated: Bool, into replay: inout Replay) {
        let streams = capture.streams.sorted { $0.key.rawValue < $1.key.rawValue }
        var positions = streams.map { _ in 0 }
        while let next = streams.indices.filter({ positions[$0] < streams[$0].value.count })
            .map({ streams[$0].value[positions[$0]].timestamp }).min() {
            let end = start + (((next - start) / Self.replayStep).rounded(.down) + 1) * Self.replayStep
            for i in streams.indices {
                let samples = streams[i].value, first = positions[i]
                var last = first
                // Written so that a time that is not a number is passed on, and dropped, rather than waited for.
                while last < samples.count, !(samples[last].timestamp >= end) || samples[last].timestamp <= next { last += 1 }
                guard last > first else { continue }
                positions[i] = last
                replay.sources.insert(streams[i].key)
                replay.swings += ingest(MotionBatch(sessionID: sessionID, source: streams[i].key, sequence: 0,
                                                    samples: Array(samples[first..<last]), isSimulated: isSimulated))
            }
            replay.events += takeEvents()
        }
        let times = streams.flatMap { [$0.value.first?.timestamp, $0.value.last?.timestamp].compactMap { $0 } }
        if let last = times.max(), last >= start { replay.times = start...max(last, replay.times?.upperBound ?? last) }
    }

    private func finish(_ replay: inout Replay) {
        replay.swings += flush()
        replay.events += takeEvents()
    }
}
