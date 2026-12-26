import CryptoKit
import Foundation
import Testing
import SwingCore
@testable import SwingStore

@Suite struct BackupTests {
    private let folder = TemporaryFolder()

    private func settings() -> UserSettings {
        var s = UserSettings()
        s.handedness = .left
        s.goal = PracticeGoal(kind: .quietHead, startDate: Date(timeIntervalSinceReferenceDate: 5))
        return s
    }

    private func calibration(_ source: SensorSource, quality: Double = 0.9) -> SensorCalibration {
        SensorCalibration(source: source, date: Date(timeIntervalSince1970: 5), addressAttitude: .identity,
                          deviceToBody: .identity, gyroBias: [0.1, 0, 0], stillness: 0.02, quality: quality)
    }

    /// A store with three sessions, and its backup in this test's folder.
    private func original() async throws -> (sessions: [SessionRecord], store: SwingStore, backup: URL) {
        let store = try SwingStore(inMemory: true)
        let sessions = [makeSession(notes: "Newest"), makeSession(swings: 0, start: 1_650_000_000), makeSession(start: 1_600_000_000)]
        for session in sessions {
            try await store.save(session)
            for i in 0..<4 { try await store.appendRaw(makeBatch(session.id, i)) }
        }
        try await store.appendRaw(makeBatch(sessions[0].id, .phone, 0))
        try await store.saveSettings(settings())
        try await store.saveCalibration(calibration(.phone))
        let made = try await store.backup()
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        let kept = folder.url.appending(path: "copy.swingbackup")
        try FileManager.default.copyItem(at: made, to: kept)
        return (sessions, store, kept)
    }

    private func expectRefusal(_ data: Data, _ words: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        let url = folder.url.appending(path: "\(UUID()).swingbackup"), store = try SwingStore(inMemory: true)
        try data.write(to: url)
        do {
            _ = try await store.restore(from: url)
            Issue.record("expected an error", sourceLocation: sourceLocation)
        } catch let error as SwingError {
            #expect(error.errorDescription?.contains(words) == true, "\(error)", sourceLocation: sourceLocation)
        }
        #expect(try await store.sessions().isEmpty, sourceLocation: sourceLocation)
    }

    @Test func movesEverythingToANewPhone() async throws {
        let (sessions, old, backup) = try await original()
        let target = folder.url.appending(path: "new")
        #expect(try await SwingStore(directory: target).restore(from: backup) == 3)
        let store = try SwingStore(directory: target)
        #expect(try await store.sessions() == sessions)
        for session in sessions {
            #expect(try await store.rawCapture(sessionID: session.id) == old.rawCapture(sessionID: session.id))
        }
        #expect(try await store.loadSettings() == settings())
        #expect(try await store.loadCalibrations() == [.phone: calibration(.phone)])
        // Again adds nothing.
        #expect(try await store.restore(from: backup) == 0)
        #expect(try await store.sessions() == sessions)
    }

    @Test func neverReplacesWhatIsHere() async throws {
        let (sessions, _, backup) = try await original()
        let store = try SwingStore(inMemory: true)
        var edited = sessions[0]
        edited.notes = "Changed here"
        edited.swings.removeLast()
        let own = makeSession(start: 1_800_000_000)
        for session in [edited, own] { try await store.save(session) }
        try await store.appendRaw(makeBatch(edited.id, 9))
        try await store.saveSettings(UserSettings())
        try await store.saveCalibration(calibration(.phone, quality: 0.1))
        #expect(try await store.restore(from: backup) == 2)
        #expect(try await store.sessions() == [own, edited, sessions[1], sessions[2]])
        #expect(try await store.rawCapture(sessionID: edited.id)[.watch] == makeBatch(edited.id, 9).samples)
        #expect(try await store.loadSettings() == UserSettings())
        #expect(try await store.loadCalibrations()[.phone]?.quality == 0.1)
    }

    /// Killed after some sessions, and between a session's recordings and the session itself.
    @Test func continuesAfterAnInterruption() async throws {
        let (sessions, old, backup) = try await original()
        let target = folder.url.appending(path: "new")
        do {
            let store = try SwingStore(directory: target)
            try await store.save(sessions[0])
            try await store.appendRaw(makeBatch(sessions[1].id, 0)) // only part of the recording
            let leftover = target.appending(path: "Raw/restoring")
            try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)
            try Data(count: 10).write(to: leftover.appending(path: "watch.swb"))
        }
        let store = try SwingStore(directory: target)
        #expect(!FileManager.default.fileExists(atPath: target.appending(path: "Raw/restoring").path))
        #expect(try await store.restore(from: backup) == 2)
        #expect(try await store.sessions() == sessions)
        #expect(try await store.rawCapture(sessionID: sessions[1].id) == old.rawCapture(sessionID: sessions[1].id))
    }

    @Test func cancellationLeavesCompleteSessionsOnly() async throws {
        let (sessions, _, backup) = try await original()
        let store = try SwingStore(inMemory: true)
        let task = Task { try await store.restore(from: backup) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try await store.sessions().allSatisfy { sessions.contains($0) })
        _ = try await store.restore(from: backup)
        #expect(try await store.sessions() == sessions)
    }

    /// The other phone has no way to continue it.
    @Test func sessionInProgressIsClosed() async throws {
        let store = try SwingStore(inMemory: true)
        var session = makeSession()
        session.endDate = nil
        try await store.save(session)
        try await store.appendRaw(makeBatch(session.id, 0))
        let copy = try SwingStore(inMemory: true)
        #expect(try await copy.restore(from: store.backup()) == 1)
        #expect(try await copy.session(id: session.id)?.endDate == session.startDate.addingTimeInterval(session.activeDuration))
        #expect(try await store.session(id: session.id)?.endDate == nil)
    }

    @Test func otherFilesAreRefused() async throws {
        try await expectRefusal(Data(), "not a Swingwright backup")
        try await expectRefusal(Data("SWBACK".utf8), "not a Swingwright backup")
        try await expectRefusal(Data("{\"app\":\"Swingwright\",\"formatVersion\":2}".utf8), "not a Swingwright backup")
        let store = try SwingStore(inMemory: true)
        for url in [folder.url.appending(path: "missing"), FileManager.default.temporaryDirectory] {
            await #expect(throws: SwingError.self) { try await store.restore(from: url) }
        }
    }

    @Test func newerFormatIsExplained() async throws {
        try await expectRefusal(Backup.magic + Data([9, 0, 0, 0]) + Data(count: 100), "newer version")
    }

    @Test func truncatedOrAlteredFilesAddNothing() async throws {
        let data = try Data(contentsOf: await original().backup)
        // Anywhere, including just before the end marker.
        for length in [12, 14, 40, data.count / 3, data.count / 2, data.count - 60, data.count - 1] {
            try await expectRefusal(data.prefix(length), "damaged")
        }
        for position in [data.count / 4, data.count / 2, data.count - 5] {
            var altered = data
            altered[position] ^= 0x10
            try await expectRefusal(altered, "damaged")
        }
        try await expectRefusal(data + Data([0]), "damaged")
    }

    /// Well-formed records with hostile content.
    private func file(_ records: [(header: String, payload: Data)]) -> Data {
        func number(_ n: Int) -> Data { Data((0..<4).map { UInt8((n >> (8 * $0)) & 255) }) }
        return records.reduce(Backup.magic + number(1)) {
            let header = Data($1.header.utf8)
            return $0 + number(header.count) + header + $1.payload + Data(SHA256.hash(data: header + $1.payload))
        }
    }

    @Test func hostileSizesAndPathsAreRefused() async throws {
        let id = UUID().uuidString, end = (#"{"kind":"end","length":0}"#, Data())
        for length in ["-1", "9223372036854775807", "4000000000"] {
            try await expectRefusal(file([("{\"kind\":\"session\",\"length\":\(length),\"session\":\"\(id)\"}", Data()), end]), "damaged")
        }
        try await expectRefusal(Backup.magic + Data([1, 0, 0, 0, 255, 255, 255, 255]) + Data(count: 50), "damaged")
        try await expectRefusal(file([("{\"kind\":\"recording\",\"length\":3,\"session\":\"\(id)\",\"source\":\"../../settings\"}", Data(count: 3)), end]), "damaged")
        try await expectRefusal(file([("{\"kind\":\"recording\",\"length\":3,\"session\":\"../..\",\"source\":\"watch\"}", Data(count: 3)), end]), "damaged")
        var session = makeSession()
        session.startDate = Date(timeIntervalSince1970: 1e300)
        let payload = try StoreJSON.encoder.encode(session)
        try await expectRefusal(file([("{\"kind\":\"session\",\"length\":\(payload.count),\"session\":\"\(session.id)\"}", payload), end]), "damaged")
        try await expectRefusal(file([("{\"kind\":\"session\",\"length\":\(payload.count),\"session\":\"\(id)\"}", payload), end]), "damaged")
        try await expectRefusal(file([("{\"kind\":\"session\",\"length\":2,\"session\":\"\(id)\"}", Data("{}".utf8)), end]), "cannot be read")
    }

    /// A recording that is not one must not get in the way of the session it came with.
    @Test func unknownRecordsAndUnreadableRecordingsAreTolerated() async throws {
        let session = makeSession(), payload = try StoreJSON.encoder.encode(session)
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        let url = folder.url.appending(path: "odd.swingbackup"), store = try SwingStore(inMemory: true)
        try file([(#"{"kind":"weather","length":4,"unit":"rain"}"#, Data(count: 4)),
                  ("{\"kind\":\"recording\",\"length\":900,\"session\":\"\(session.id)\",\"source\":\"watch\"}", Data(repeating: 7, count: 900)),
                  ("{\"kind\":\"session\",\"length\":\(payload.count),\"session\":\"\(session.id)\"}", payload),
                  (#"{"kind":"end","length":0}"#, Data())]).write(to: url)
        #expect(try await store.restore(from: url) == 1)
        #expect(try await store.sessions() == [session])
        #expect(try await store.rawCapture(sessionID: session.id).streams.isEmpty)
    }
}
