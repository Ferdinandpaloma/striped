import Foundation
import Testing
import SwingAnalytics
import SwingCore
import SwingSimulation
import SwingStore
@testable import SwingSession

/// Limits are far above what a Mac needs in a debug build; they catch work that grows with the length of a session.
@Suite(.serialized) struct PerformanceTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "Performance-\(UUID().uuidString)")

    /// Megabytes, as the system counts them against an app.
    private func memory() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return Double(info.phys_footprint) / 1e6
    }

    @MainActor @Test func twoHourSession() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let clock = ContinuousClock()
        // Two minutes of practice, repeated.
        let piece = await Task.detached { SimulatedSession.range(club: .iron, swings: 12, rig: SensorRig(seed: 3)).generate() }.value
        let length = piece.range.upperBound - piece.range.lowerBound + 0.01, rounds = Int((7_200 / length).rounded(.up))
        let rig = try Rig(store: SwingStore(directory: folder), analyzer: SwingAnalyzer()), controller = rig.controller
        await controller.start(club: .iron)
        let id = try #require(controller.session?.id), template = piece.capture.batches(sessionID: id, interval: 1)
        let before = memory()
        var times: [Duration] = [], highest = before
        for round in 0..<rounds {
            let start = clock.now
            for var batch in template {
                for i in batch.samples.indices { batch.samples[i].timestamp += Double(round) * length }
                [rig.watch, rig.headphones, rig.phone].first { $0.source == batch.source }?.output.send(batch)
            }
            // The last swing of a round may wait for the next one.
            while controller.swings.count < (round + 1) * 12 - 1, clock.now - start < .seconds(20) {
                try await Task.sleep(for: .milliseconds(5))
            }
            times.append(clock.now - start)
            highest = max(highest, memory())
        }
        let stopping = clock.now
        let finished = try #require(await controller.stop())
        #expect(finished.swings.count == rounds * 12)
        #expect(clock.now - stopping < .seconds(40))
        #expect(highest - before < 300, "live memory grew by \(highest - before) MB")
        // Saving after every swing must not get slower and slower.
        let early = times.prefix(10).reduce(.zero, +), late = times.suffix(10).reduce(.zero, +)
        #expect(late < early * 5, "\(early) at first, \(late) at the end")

        let reading = clock.now
        for swing in finished.swings.suffix(30) {
            let part = try await rig.store.rawCapture(sessionID: id, in: swing.timeline.address...swing.timeline.finish)
            #expect(part[.watch].count > 100)
        }
        #expect(clock.now - reading < .seconds(3))
        // Reanalysis reads the recording in pieces.
        let idle = memory()
        let watching = Task.detached { () -> Double in
            var highest = 0.0
            while !Task.isCancelled { highest = max(highest, self.memory()); try? await Task.sleep(for: .milliseconds(5)) }
            return highest
        }
        let analyzing = clock.now
        let replayed = try await SwingPipeline.reanalyze(sessionID: id, in: rig.store, analyzer: SwingAnalyzer(),
                                                         context: AnalysisContext(club: .iron, settings: UserSettings()),
                                                         startDate: finished.startDate, isSimulated: false)
        let analysis = clock.now - analyzing
        watching.cancel()
        let replayMemory = await watching.value - idle
        #expect(replayed.swings.count == rounds * 12)
        #expect(replayMemory < 100, "reanalysis used \(replayMemory) MB")
        print("Reanalysis of two hours: \(analysis), memory +\(Int(replayMemory)) MB")
        print("Two hours: \(times.reduce(.zero, +)) live, first rounds \(early), last \(late), memory +\(Int(highest - before)) MB")
    }

    @Test func historyOfSeveralHundredSessions() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let clock = ContinuousClock()
        let metrics = MetricKind.allCases.map { Metric(kind: $0, value: 12.3456, provenance: .measured, confidence: 0.9, sources: [.watch]) }
        do {
            let store = try SwingStore(directory: folder)
            for day in 0..<300 {
                let id = UUID(), start = Date(timeIntervalSince1970: Double(day) * 86_400)
                try await store.save(SessionRecord(id: id, startDate: start, endDate: start, club: .iron, swings: (1...40).map {
                    SwingRecord(sessionID: id, index: $0, date: start, club: .iron, timeline: FakeDetectorTimeline.at(Double($0) * 10),
                                metrics: metrics, quality: [], confidence: 1)
                }))
            }
        }
        let store = try SwingStore(directory: folder)
        let opening = clock.now
        let sessions = try await store.sessions()
        let first = clock.now - opening
        #expect(sessions.count == 300 && sessions.allSatisfy { $0.swings.count == 40 && $0.swings[0].metrics.count == metrics.count })
        #expect(first < .seconds(15))
        let again = clock.now
        for _ in 0..<20 { _ = try await store.sessions() }
        #expect(clock.now - again < .seconds(2))
        print("History: 300 sessions with 12000 swings read in \(first)")
    }
}
