import Foundation
import Testing
import SwingCore
import SwingStore
@testable import SwingSession

@MainActor @Suite struct RobustnessTests {
    private func watchConfig(_ id: UUID = UUID(), club: Club = .wedge) -> WatchSessionConfig {
        WatchSessionConfig(sessionID: id, startDate: Date(), club: club, settings: UserSettings())
    }

    // MARK: Slow and full disks

    @Test func slowDiskLosesNothingWhenStopping() async throws {
        let rig = try Rig(sources: [.watch])
        rig.faults.delay = .milliseconds(40)
        await rig.controller.start(club: .iron)
        for t in 0..<20 { rig.watch.emit(Double(t)..<Double(t + 1), impacts: [5, 15]) }
        let finished = try #require(await rig.controller.stop()) // most batches are still waiting
        #expect(finished.swings.map(\.timeline.impact) == [5, 15] && finished.swings.map(\.index) == [1, 2])
        #expect(try await rig.store.rawCapture(sessionID: finished.id)[.watch].count == 1_000)
        #expect(try await rig.store.session(id: finished.id) == finished)
        // Nothing left over reaches the next session.
        await rig.controller.start(club: .iron)
        await rig.settle()
        #expect(rig.controller.swings.isEmpty)
        await rig.controller.stop()
    }

    @Test func fullDiskIsReportedOnceAndPracticeContinues() async throws {
        let rig = try Rig(sources: [.watch]), controller = rig.controller
        await controller.start(club: .iron)
        rig.faults.writeError = .storage("No space left.")
        rig.watch.emit(0..<8, impacts: [5])
        #expect(await eventually { controller.errorMessage == "No space left." && controller.swings.count == 1 })
        controller.errorMessage = nil
        for t in 8..<20 { rig.watch.emit(Double(t)..<Double(t + 1), impacts: [15]) }
        #expect(await eventually { controller.swings.count == 2 })
        #expect(controller.errorMessage == nil)
        // The result that matters is reported again, and saved once there is space.
        rig.faults.writeError = nil
        await controller.stop()
        #expect(controller.errorMessage == nil)
        #expect(try await rig.store.sessions().first?.swings.count == 2)
    }

    @Test func unreadableSettingsAreNotOverwritten() async throws {
        let store = try SwingStore(inMemory: true)
        var saved = UserSettings()
        saved.hasCompletedOnboarding = true
        saved.handedness = .left
        try await store.saveSettings(saved)
        try await store.save(SessionRecord(startDate: Date(timeIntervalSince1970: 1_000), club: .iron))
        let rig = try Rig(store: store)
        rig.faults.settingsError = .storage("Locked.")
        await rig.controller.bootstrap()
        #expect(rig.controller.errorMessage == "Locked.")
        rig.controller.settings.detectionSensitivity = 0.9
        await rig.settle()
        #expect(try await store.loadSettings() == saved)
        // One failure does not keep the rest from loading.
        #expect(try await store.sessions().allSatisfy { $0.endDate != nil })
    }

    // MARK: Overlapping commands

    @Test func stopWhileResumingEndsTheSession() async throws {
        let rig = try Rig(sources: [.watch]), controller = rig.controller
        await controller.start(club: .iron)
        await controller.pause()
        rig.watch.resumeDelay = .milliseconds(100)
        let resuming = Task { await controller.resume() }
        await Task.yield()
        let finished = await controller.stop()
        await resuming.value
        #expect(finished?.endDate != nil && controller.state == .idle)
        #expect(rig.watch.calls.last == "stop")
    }

    @Test func resumeWhilePausingLeavesSensorsRunning() async throws {
        let rig = try Rig(sources: [.watch]), controller = rig.controller
        await controller.start(club: .iron)
        rig.watch.pauseDelay = .milliseconds(100)
        let pausing = Task { await controller.pause() }
        #expect(await eventually { controller.state == .paused })
        await controller.resume()
        await pausing.value
        #expect(controller.state == .recording && rig.watch.calls == ["start", "pause", "resume"])
        await controller.stop()
    }

    @Test func stopWhileStartingEndsTheSession() async throws {
        let rig = try Rig(sources: [.watch]), controller = rig.controller
        rig.watch.startDelay = .milliseconds(100)
        let starting = Task { await controller.start(club: .iron) }
        #expect(await eventually { controller.state == .starting })
        #expect(await controller.stop() != nil)
        await starting.value
        #expect(controller.state == .idle && rig.watch.calls == ["start", "stop"])
    }

    @Test func microphoneStopsWhenTheSessionEndsDuringThePermissionQuestion() async throws {
        let rig = try Rig(sources: [.watch]), controller = rig.controller
        controller.settings.audio.spokenLabelsEnabled = true
        rig.labels.permissionDelay = .milliseconds(500)
        let starting = Task { await controller.start(club: .iron) }
        #expect(await eventually { controller.state == .recording })
        await controller.stop()
        await starting.value
        #expect(!rig.labels.isListening)
    }

    @Test func spokenNameLastsUntilTheClubIsChangedByHand() async throws {
        let rig = try Rig(sources: [.watch]), controller = rig.controller
        controller.settings.audio.spokenLabelsEnabled = true
        await controller.start(club: .iron)
        rig.labels.say?("56 degree", .wedge)
        #expect(await eventually { controller.session?.club == .wedge })
        #expect(controller.nextLabel == "56 degree")
        await controller.changeClub(.driver)
        #expect(controller.nextLabel == nil && controller.session?.club == .driver)
        await controller.stop()
    }

    // MARK: The watch

    @Test func watchStartInterruptsCalibration() async throws {
        let rig = try Rig(sources: [.watch, .phone]), controller = rig.controller, config = watchConfig()
        await controller.bootstrap()
        let calibrating = Task { await controller.calibrate(.phone) }
        #expect(await eventually { rig.phone.calls.last == "start" })
        rig.watch.remote.send(.start(config))
        #expect(await calibrating.value == nil)
        #expect(await eventually { controller.state == .recording && controller.session?.id == config.sessionID })
        #expect(controller.calibrations.isEmpty && controller.errorMessage?.contains("watch") == true)
        await controller.stop()
    }

    @Test func watchStartWhileStoppingIsNotLost() async throws {
        let rig = try Rig(sources: [.watch]), controller = rig.controller, next = watchConfig()
        await controller.bootstrap()
        await controller.start(club: .iron)
        let stopping = Task { await controller.stop() }
        #expect(await eventually { controller.state == .stopping })
        rig.watch.remote.send(.start(next))
        #expect(await stopping.value?.id != next.sessionID)
        #expect(await eventually { controller.state == .recording && controller.session?.id == next.sessionID })
        await controller.stop()
        #expect(try await rig.store.sessions().count == 2)
    }

    /// This app was closed while the watch kept recording, and hears about the session again.
    @Test func sessionStartedAgainContinuesInsteadOfBeingReplaced() async throws {
        let rig = try Rig(sources: [.watch]), config = watchConfig()
        await rig.controller.bootstrap()
        rig.watch.remote.send(.start(config))
        #expect(await eventually { rig.controller.state == .recording })
        rig.watch.emit(0..<8, impacts: [5])
        #expect(await eventually { rig.controller.swings.count == 1 })
        await rig.controller.stop()
        let relaunched = try Rig(sources: [.watch], store: rig.store), controller = relaunched.controller
        await controller.bootstrap()
        relaunched.watch.remote.send(.start(config))
        #expect(await eventually { controller.state == .recording })
        #expect(controller.swings.count == 1 && controller.session?.endDate == nil)
        relaunched.watch.emit(6..<18, impacts: [15])
        #expect(await eventually { controller.swings.count == 2 })
        await controller.stop()
        #expect(try await rig.store.sessions().map { $0.swings.map(\.timeline.impact) } == [[5, 15]])
    }

    @Test func dataFromBeforeThePauseIsKeptWhenItArrivesDuringThePause() async throws {
        let rig = try Rig(sources: [.watch]), controller = rig.controller
        await controller.start(club: .iron)
        rig.watch.emit(0..<4)
        await rig.settle()
        controller.uptime = { 10 }
        await controller.pause()
        rig.watch.emit(4..<9, impacts: [6])   // out of reach until now
        rig.watch.emit(9..<30, impacts: [20]) // moved while paused
        #expect(await eventually { controller.swings.count == 1 })
        let finished = try #require(await controller.stop())
        #expect(finished.swings.map(\.timeline.impact) == [6])
        #expect(try await rig.store.rawCapture(sessionID: finished.id)[.watch].last?.timestamp == 10)
    }

    // MARK: Analysis after the fact

    @Test func interruptedSessionGetsTheSwingThatWasNotSaved() async throws {
        let store = try SwingStore(inMemory: true), id = UUID()
        try await store.save(SessionRecord(id: id, startDate: Date(timeIntervalSince1970: 1_000), activeDuration: 9, club: .iron, sources: [.watch]))
        try await store.appendRaw(FakeSource.batch(.watch, 0..<9, impacts: [5], session: id))
        let rig = try Rig(sources: [.watch], store: store)
        await rig.controller.bootstrap()
        var record: SessionRecord?
        for _ in 0..<200 where record?.swings.isEmpty != false {
            record = try await store.session(id: id)
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(record?.swings.count == 1 && record?.endDate == Date(timeIntervalSince1970: 1_009))
    }

    @Test func editsDuringReanalysisAreKept() async throws {
        let rig = try Rig(sources: [.watch]), controller = rig.controller
        await controller.start(club: .iron)
        rig.watch.emit(0..<19, impacts: [5, 15])
        #expect(await eventually { controller.swings.count == 2 })
        let session = try #require(await controller.stop())
        rig.faults.delay = .milliseconds(100)
        async let analysis: Void = controller.reanalyze(sessionID: session.id)
        await Task.yield()
        async let label: Void = controller.setLabel("7 iron", swing: session.swings[0])
        async let deletion: Void = controller.deleteSwing(session.swings[1])
        _ = await (analysis, label, deletion)
        let stored = try #require(try await rig.store.session(id: session.id))
        #expect(stored.swings.map(\.label) == ["7 iron"] && stored == controller.session)
    }

    @Test func clubChangesSurviveReanalysis() async throws {
        let rig = try Rig(sources: [.watch]), controller = rig.controller
        await controller.start(club: .driver)
        rig.watch.emit(0..<8, impacts: [5])
        #expect(await eventually { controller.swings.count == 1 })
        controller.uptime = { 12 }
        await controller.changeClub(.putter)
        rig.watch.emit(20..<28, impacts: [25])
        #expect(await eventually { controller.swings.count == 2 })
        let missing = [FakeSource.batch(.watch, 8..<20, impacts: [10, 15], session: controller.session!.id)]
        await controller.importBatches(missing, config: watchConfig(controller.session!.id, club: .putter))
        let finished = try #require(await controller.stop())
        #expect(finished.swings.map(\.timeline.impact) == [5, 10, 15, 25])
        #expect(finished.swings.map(\.club) == [.driver, .driver, .putter, .putter])
        // Without the log of the running session the swings themselves tell.
        #expect(PracticeController.clubs(in: finished).map(\.club) == [.driver, .putter])
    }

    @Test func mergingNeverDropsSeenSwings() {
        func swing(_ impact: Double, club: Club = .iron) -> SwingRecord {
            SwingRecord(sessionID: UUID(), index: 0, date: Date(), club: club, timeline: FakeDetectorTimeline.at(impact),
                        metrics: [], quality: [], confidence: 1)
        }
        var record = SessionRecord(startDate: Date(), club: .iron, swings: [swing(5, club: .driver), swing(30)], removedImpacts: [50])
        let ids = record.swings.map(\.id)
        record.merge([swing(5.1), swing(10), swing(50.2), swing(60)], within: 0.5)
        #expect(record.swings.map(\.timeline.impact) == [5.1, 10, 30, 60] && record.swings.map(\.index) == [1, 2, 3, 4])
        #expect(record.swings[0].id == ids[0] && record.swings[0].club == .driver && record.swings[2].id == ids[1])
    }

    @Test func golferFlagsOutliveRejections() {
        let flag = DetectionEvent(time: 0, source: nil, kind: .flaggedMissed)
        let many = (1...1_500).map { DetectionEvent(time: Double($0), source: .watch, kind: .rejected) }
        let kept = PracticeController.trimmed([flag] + many)
        #expect(kept.count == 1_000 && kept.first == flag && kept.last == many.last)
    }
}
