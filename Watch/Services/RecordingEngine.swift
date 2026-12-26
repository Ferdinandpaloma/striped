import Foundation
import SwingAnalytics
import SwingCore

enum EngineEvent: Sendable {
    case swing(DetectedSwing)
    case rate(Double)
    case clock(MonotonicClock)
    case storageFailed(String)
}

/// Off-main processing of the motion stream: decimation, batching, persistence and the live swing preview.
actor RecordingEngine {
    let events: AsyncStream<EngineEvent>
    private let continuation: AsyncStream<EngineEvent>.Continuation
    private let analyzer = SwingAnalyzer()
    private var outbox: Outbox?
    private var assembler: BatchAssembler?
    private var decimator: SampleDecimator?
    private var decimatorRate = 0.0
    private var detector: (any SwingDetecting)?
    private var meter = RateMeter()
    private var clock: MonotonicClock?
    private var didReportStorage = false

    init() { (events, continuation) = AsyncStream<EngineEvent>.makeStream() }

    /// Simulated sessions pass no outbox: they never leave the watch.
    func begin(_ config: WatchSessionConfig, firstSequence: Int, outbox: Outbox?) {
        self.outbox = outbox
        assembler = BatchAssembler(sessionID: config.sessionID, firstSequence: firstSequence, isSimulated: outbox == nil)
        // A calibration is a moment of stillness; nothing in it is a swing.
        detector = config.isCalibration ? nil : analyzer.makeDetector(source: .watch, club: config.club, settings: config.detectorSettings)
        decimator = nil
        clock = nil
        didReportStorage = false
        meter.reset()
    }

    /// Retunes the preview. A swing in progress is dropped here; the iPhone still analyzes it.
    func changeClub(_ config: WatchSessionConfig) {
        guard detector != nil else { return }
        detector = analyzer.makeDetector(source: .watch, club: config.club, settings: config.detectorSettings)
    }

    var nextSequence: Int { assembler?.nextSequence ?? 0 }

    func ingest(_ delivery: MotionDelivery) async {
        if clock == nil, let newest = delivery.samples.last?.timestamp {
            let match = MonotonicClock.matching(sampleTime: newest, uptime: delivery.uptime, continuous: delivery.continuous)
            clock = match
            continuation.yield(.clock(match))
        }
        if decimator == nil || decimatorRate != delivery.inputRate {
            decimatorRate = delivery.inputRate
            decimator = SampleDecimator(inputRate: delivery.inputRate)
        }
        await ingest(decimator?.process(delivery.samples) ?? delivery.samples)
    }

    func ingest(_ samples: [MotionSample]) async {
        guard let last = samples.last else { return }
        meter.add(count: samples.count, endingAt: last.timestamp)
        for sample in samples {
            if let swing = detector?.process(sample) { continuation.yield(.swing(swing)) }
        }
        let batches = assembler?.append(samples, wallClockOffset: wallClockOffset) ?? []
        for batch in batches { await store(batch) }
        if !batches.isEmpty, let rate = meter.rate { continuation.yield(.rate(rate)) }
    }

    /// Completes the current batch and forgets any swing in progress. Used for pause and stop.
    func flush() async {
        if let batch = assembler?.flush(wallClockOffset: wallClockOffset) { await store(batch) }
        detector?.reset()
        decimator?.reset()
        meter.reset()
    }

    func end() async {
        await flush()
        assembler = nil
        detector = nil
        outbox = nil
    }

    private var wallClockOffset: TimeInterval { Date().timeIntervalSince1970 - (clock ?? .uptime).now() }

    private func store(_ batch: MotionBatch) async {
        guard let outbox else { return }
        do { try await outbox.enqueue(batch) } catch {
            guard !didReportStorage else { return }
            didReportStorage = true
            continuation.yield(.storageFailed(error.localizedDescription))
        }
    }
}
