import Foundation
import Testing
import SwingCore
@testable import SwingStore

/// A folder removed when the test ends.
final class TemporaryFolder {
    let url = FileManager.default.temporaryDirectory.appending(path: "StoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    deinit { try? FileManager.default.removeItem(at: url) }
    func raw(_ session: UUID, _ source: SensorSource) -> URL { url.appending(path: "Raw/\(session.uuidString)/\(source.rawValue).swb") }
}

func makeSwing(_ session: UUID, _ index: Int) -> SwingRecord {
    let t = Double(index) * 10
    return SwingRecord(
        sessionID: session, index: index, date: Date(timeIntervalSince1970: 1_700_000_000.123 + t), club: .driver,
        timeline: SwingTimeline(address: t, takeaway: t + 1, backswing: t + 1.1, top: t + 1.8, transition: t + 1.8,
                                downswing: t + 1.85, impact: t + 2.1, followThrough: t + 2.12, finish: t + 2.5),
        metrics: [Metric(kind: .tempoRatio, value: 2.75, provenance: .calculated, confidence: 0.9, sources: [.watch]),
                  Metric(kind: .hipTurnBackswing, value: 43.5, provenance: .estimated, confidence: 0.6, sources: [.phone])],
        quality: [StreamQuality(source: .watch, sampleRate: 99.5, completeness: 0.98, largestGap: 0.03, clockUncertainty: 0.004)],
        confidence: 0.85, isSimulated: true, isPracticeSwing: index == 2,
        label: index == 1 ? "7 iron" : nil, path: PathSketch(x: [0, -1, 0.5, 1], y: [0, 1, 0, 1], top: 1, impact: 2),
        hipTurn: HipTurnCurve(degrees: (0..<32).map { -Float($0) }), startLine: index == 1 ? .right : nil)
}

func makeSession(swings: Int = 3, start: Double = 1_700_000_000.5, notes: String = "") -> SessionRecord {
    let id = UUID()
    return SessionRecord(
        id: id, startDate: Date(timeIntervalSince1970: start), endDate: Date(timeIntervalSince1970: start + 600),
        activeDuration: 512.25, club: .driver, swings: (0..<swings).map { makeSwing(id, $0 + 1) }, sources: [.watch, .phone],
        isSimulated: true,
        insights: [CoachingInsight(ruleID: "tempo", severity: .attention, title: "Tempo", explanation: "Why", evidence: "2.7 : 1",
                                   drill: Drill(name: "Count", steps: ["One", "Two"]), metric: .tempoRatio, confidence: 0.7)],
        notes: notes, removedImpacts: [77.5],
        events: [DetectionEvent(time: 12.1, source: .watch, kind: .detected, value: 0.85),
                 DetectionEvent(time: 40, source: .watch, kind: .rejected, reason: "tempoRatio", value: 0.9, limit: 1.2),
                 DetectionEvent(time: 50, source: nil, kind: .flaggedMissed)])
}

func makeBatch(_ session: UUID, _ sequence: Int, count: Int = 10) -> MotionBatch { makeBatch(session, .watch, sequence, count: count) }

func makeBatch(_ session: UUID, _ source: SensorSource, _ sequence: Int, count: Int = 10) -> MotionBatch {
    MotionBatch(sessionID: session, source: source, sequence: sequence, samples: (0..<count).map {
        MotionSample(timestamp: 100 + Double(sequence * count + $0) / 100, attitude: .identity,
                     rotationRate: [Double(sequence), 0, 0], userAcceleration: [0.5, 0, 0], gravity: [0, 0, -1])
    }, isSimulated: true)
}

@Suite struct SessionPersistenceTests {
    @Test func survivesRelaunch() async throws {
        let folder = TemporaryFolder()
        let older = makeSession(start: 1_600_000_000), newer = makeSession(notes: "Windy \u{1F3CC}\u{FE0F}")
        var settings = UserSettings()
        settings.handedness = .left
        settings.targets[.driver] = SwingTargets(tempoRatio: 3.3, backswingDuration: 0.9)
        let calibration = SensorCalibration(source: .phone, date: Date(timeIntervalSince1970: 5), addressAttitude: .identity,
                                            deviceToBody: .identity, gyroBias: [0.1, 0, 0], stillness: 0.02, quality: 0.9)
        do {
            let store = try SwingStore(directory: folder.url)
            for session in [newer, older] { try await store.save(session) }
            try await store.saveSettings(settings)
            try await store.saveCalibration(calibration)
            try await store.appendRaw(makeBatch(newer.id, 0))
        }
        let store = try SwingStore(directory: folder.url)
        #expect(try await store.sessions() == [newer, older])
        #expect(try await store.session(id: older.id) == older)
        #expect(try await store.session(id: UUID()) == nil)
        #expect(try await store.loadSettings() == settings)
        #expect(try await store.loadCalibrations() == [.phone: calibration])
        #expect(try await store.rawCapture(sessionID: newer.id)[.watch].count == 10)
    }

    @Test func saveReplacesAndRemovesSwings() async throws {
        let store = try SwingStore(inMemory: true)
        var session = makeSession(swings: 4)
        try await store.save(session)
        session.swings.remove(at: 1)
        for i in session.swings.indices { session.swings[i].index = i + 1 }
        session.swings[0].isPracticeSwing = true
        session.swings.append(makeSwing(session.id, 4))
        session.endDate = nil
        session.insights = []
        try await store.save(session)
        #expect(try await store.sessions() == [session])
        // Later changes reach lists that were already loaded.
        session.notes = "Edited"
        try await store.save(session)
        let other = makeSession(start: 1_800_000_000)
        try await store.save(other)
        #expect(try await store.sessions() == [other, session])
        try await store.deleteSession(id: other.id)
        #expect(try await store.sessions() == [session])
    }

    @Test func deletionRemovesRowsAndFiles() async throws {
        let folder = TemporaryFolder(), store = try SwingStore(directory: folder.url)
        let a = makeSession(), b = makeSession()
        for session in [a, b] {
            try await store.save(session)
            try await store.appendRaw(makeBatch(session.id, 0))
        }
        try await store.deleteSession(id: a.id)
        #expect(try await store.sessions().map(\.id) == [b.id])
        #expect(!FileManager.default.fileExists(atPath: folder.raw(a.id, .watch).path))
        #expect(FileManager.default.fileExists(atPath: folder.raw(b.id, .watch).path))
        // The id can be used again.
        try await store.appendRaw(makeBatch(a.id, 5))
        #expect(try await store.rawCapture(sessionID: a.id)[.watch].count == 10)

        try await store.saveSettings(UserSettings())
        try await store.deleteAllData()
        #expect(try await store.sessions().isEmpty)
        #expect(try await store.rawCapture(sessionID: b.id).streams.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).allSatisfy { !$0.hasSuffix(".json") })
        try await store.appendRaw(makeBatch(b.id, 0))
    }

    @Test func inMemoryStoresAreIndependentAndCleanUp() async throws {
        let first = try SwingStore(inMemory: true), second = try SwingStore(inMemory: true)
        try await first.save(makeSession())
        #expect(try await second.sessions().isEmpty)
    }

    @Test func unopenableStoreExplainsItself() throws {
        let folder = TemporaryFolder()
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        try Data("not a folder".utf8).write(to: folder.url.appending(path: "Raw"))
        do {
            _ = try SwingStore(directory: folder.url)
            Issue.record("expected an error")
        } catch let error as SwingError {
            #expect(error.errorDescription?.contains("practice history") == true)
        }
    }
}

@Suite struct RawRecordingTests {
    @Test func ordersAndDeduplicates() async throws {
        let store = try SwingStore(inMemory: true), id = UUID()
        for sequence in [0, 2, 1, 2, 0] { try await store.appendRaw(makeBatch(id, sequence)) }
        try await store.appendRaw(makeBatch(id, .phone, 0))
        try await store.appendRaw(MotionBatch(sessionID: id, source: .headphones, sequence: 0, samples: []))
        let capture = try await store.rawCapture(sessionID: id)
        #expect(Set(capture.streams.keys) == [.watch, .phone])
        #expect(capture[.watch] == (0..<3).flatMap { makeBatch(id, $0).samples })
    }

    @Test func rangeReadMatchesClippingTheWholeRecording() async throws {
        let store = try SwingStore(inMemory: true), id = UUID()
        for sequence in [0, 2, 1, 3, 2] { try await store.appendRaw(makeBatch(id, sequence)) }
        let all = try await store.rawCapture(sessionID: id)
        let times = all[.watch].map(\.timestamp)
        for range in [times[5]...times[25], times[0]...times[0], (times.last! + 1)...(times.last! + 2)] {
            #expect(try await store.rawCapture(sessionID: id, in: range) == all.clipped(to: range))
        }
    }

    @Test func nextTimeWalksThroughEverySample() async throws {
        let store = try SwingStore(inMemory: true), id = UUID()
        #expect(try await store.nextRawTime(sessionID: id, from: 0) == nil)
        for sequence in [0, 7, 1, 1] { try await store.appendRaw(makeBatch(id, sequence)) }
        try await store.appendRaw(makeBatch(id, .phone, 3))
        let expected = Set(try await store.rawCapture(sessionID: id).streams.values.joined().map(\.timestamp)).sorted()
        var found: [TimeInterval] = [], from = -TimeInterval.infinity
        while let next = try await store.nextRawTime(sessionID: id, from: from), found.count <= expected.count {
            found.append(next)
            from = next.nextUp
        }
        #expect(found == expected)
    }

    @Test func tornWriteLosesOnlyItself() async throws {
        let folder = TemporaryFolder(), id = UUID(), file = folder.raw(id, .watch)
        var store = try SwingStore(directory: folder.url)
        for sequence in 0..<3 { try await store.appendRaw(makeBatch(id, sequence)) }
        let size = try Data(contentsOf: file).count
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(size - 7))
        try handle.close()
        #expect(try await store.rawCapture(sessionID: id)[.watch].count == 20)
        store = try SwingStore(directory: folder.url)
        try await store.appendRaw(makeBatch(id, 3))
        #expect(try await store.rawCapture(sessionID: id)[.watch].map(\.timestamp)
                == [0, 1, 3].flatMap { makeBatch(id, $0).samples }.map(\.timestamp))
    }

    @Test func recordingsAreExcludedFromBackup() throws {
        let folder = TemporaryFolder()
        _ = try SwingStore(directory: folder.url)
        #expect(try folder.url.appending(path: "Raw").resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }
}

@Suite struct SettingsFileTests {
    private func custom() -> UserSettings {
        var s = UserSettings()
        s.hasCompletedOnboarding = true
        s.handedness = .left
        s.detectionSensitivity = 0.7
        s.heightInches = 70.5
        s.audio.volume = 0.3
        s.audio.spokenMetrics = [.hipTurnBackswing, .tempoRatio]
        s.metronome.ratio = 2.5
        s.metronome.sound = .wood
        s.audio.spokenLabelsEnabled = true
        s.goal = PracticeGoal(kind: .quietHead, startDate: Date(timeIntervalSinceReferenceDate: 700_000_000))
        var tuning = DetectorTuning()
        tuning.peakRateScale = 0.8
        tuning.minimumPlanarity = 0.4
        s.detectorTuning = ["full": tuning, "putt": tuning]
        s.targets[.putter] = SwingTargets(tempoRatio: 2.2, tempoTolerance: 0.1, backswingDuration: 0.65)
        return s
    }

    private func edited(_ change: (inout [String: Any]) -> Void) throws -> Data {
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(custom())) as! [String: Any]
        change(&object)
        return try JSONSerialization.data(withJSONObject: object)
    }

    @Test func olderFileKeepsEverythingItHas() throws {
        let data = try edited { object in
            object["saveWorkouts"] = nil
            object["watchCrown"] = nil
            var audio = object["audio"] as! [String: Any]
            audio["warningsEnabled"] = nil
            object["audio"] = audio
            var targets = object["targets"] as! [Any]
            var putter = targets[1] as! [String: Any]
            putter["tempoTolerance"] = nil
            targets[1] = putter
            object["targets"] = targets
        }
        var expected = custom()
        expected.targets[.putter]?.tempoTolerance = 0.3 // default for the missing field
        #expect(SettingsFile.decode(data) == expected)
    }

    @Test func unreadableValuesCostOnlyThemselves() throws {
        let data = try edited { object in
            object["handedness"] = "ambidextrous"
            object["futureOption"] = ["a": 1]
            object["targets"] = (object["targets"] as! [Any]) + ["laserClub", ["tempoRatio": 1]]
        }
        var expected = custom()
        expected.handedness = .right
        #expect(SettingsFile.decode(data) == expected)
    }

    /// As version 0.1.0 wrote it, before goals, tuning, sounds and spoken labels existed.
    @Test func fileFromTheFirstVersionGetsDefaultsForNewFields() throws {
        let data = try edited { object in
            object["goal"] = nil
            object["detectorTuning"] = nil
            for (group, key) in [("audio", "spokenLabelsEnabled"), ("metronome", "sound")] {
                var fields = object[group] as! [String: Any]
                fields[key] = nil
                object[group] = fields
            }
        }
        var expected = custom()
        expected.goal = nil
        expected.detectorTuning = [:]
        expected.audio.spokenLabelsEnabled = false
        expected.metronome.sound = .tones
        #expect(SettingsFile.decode(data) == expected)
    }

    @Test func heightIsOptional() async throws {
        let folder = TemporaryFolder()
        try await SwingStore(directory: folder.url).saveSettings(custom())
        #expect(try await SwingStore(directory: folder.url).loadSettings().heightInches == 70.5)
        // Written before camera mode asked for a height, and with one that cannot be read.
        var expected = custom()
        expected.heightInches = nil
        #expect(try SettingsFile.decode(edited { $0["heightInches"] = nil }) == expected)
        #expect(try SettingsFile.decode(edited { $0["heightInches"] = "tall" }) == expected)
    }

    @Test func damagedNewFieldsCostOnlyThemselves() throws {
        let data = try edited { object in
            object["goal"] = ["kind": "flyingCarpet", "startDate": 1]
            var metronome = object["metronome"] as! [String: Any]
            metronome["sound"] = 7
            object["metronome"] = metronome
            var tuning = object["detectorTuning"] as! [String: Any]
            var full = tuning["full"] as! [String: Any]
            full["minimumPlanarity"] = "wide"
            tuning["full"] = full
            tuning["putt"] = 3
            object["detectorTuning"] = tuning
            var audio = object["audio"] as! [String: Any]
            audio["spokenMetrics"] = ["hipTurnBackswing", "carryDistance", "tempoRatio"]
            object["audio"] = audio
        }
        var expected = custom()
        expected.goal = nil
        expected.metronome.sound = .tones
        expected.detectorTuning["full"]?.minimumPlanarity = nil
        expected.detectorTuning["putt"] = nil
        #expect(SettingsFile.decode(data) == expected)
        // And damage elsewhere does not cost the new fields.
        let other = try #require(SettingsFile.decode(edited { $0["handedness"] = 1 }))
        #expect(other.goal == custom().goal && other.detectorTuning == custom().detectorTuning && other.metronome.sound == .wood)
    }

    @Test func corruptFileIsSetAsideAndReplaced() async throws {
        let folder = TemporaryFolder(), store = try SwingStore(directory: folder.url)
        for name in ["settings.json", "calibrations.json"] {
            try Data("{\"handed".utf8).write(to: folder.url.appending(path: name))
        }
        #expect(try await store.loadSettings() == UserSettings())
        #expect(try await store.loadCalibrations().isEmpty)
        #expect(FileManager.default.fileExists(atPath: folder.url.appending(path: "settings.damaged.json").path))
        try await store.saveSettings(custom())
        #expect(try await store.loadSettings() == custom())
    }
}

@Suite struct ExportTests {
    /// Minimal RFC 4180 reader.
    private func parse(_ text: String) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = "", quoted = false
        let s = Array(text.unicodeScalars)
        var i = 0
        while i < s.count {
            let c = s[i]
            if quoted {
                if c == "\"", i + 1 < s.count, s[i + 1] == "\"" { field.unicodeScalars.append(c); i += 1 }
                else if c == "\"" { quoted = false } else { field.unicodeScalars.append(c) }
            } else if c == "\"" { quoted = true }
            else if c == "," { row.append(field); field = "" }
            else if c == "\n" { row.append(field); rows.append(row); row = []; field = "" }
            else if c != "\r" { field.unicodeScalars.append(c) }
            i += 1
        }
        return rows
    }

    @Test func csvHasOneRowPerSwing() async throws {
        let store = try SwingStore(inMemory: true)
        let notes = "Said \"slow, slow\"\r\nthen fast"
        let a = makeSession(swings: 2, start: 1_600_000_000, notes: notes), b = makeSession(swings: 1), empty = makeSession(swings: 0)
        for session in [a, b, empty] { try await store.save(session) }
        let url = try await store.export(sessionIDs: [b.id, a.id, empty.id], format: .csv)
        #expect(url.pathExtension == "csv")
        let rows = parse(try String(contentsOf: url, encoding: .utf8))
        #expect(rows.count == 4 && rows.allSatisfy { $0.count == rows[0].count })
        let first = Dictionary(uniqueKeysWithValues: zip(rows[0], rows[1]))
        #expect(first["session_id"] == a.id.uuidString && first["session_notes"] == notes)
        #expect(first["label"] == "7 iron" && first["start_direction"] == "right" && first["tempoRatio (ratio to 1)"] == "2.75" && first["tempoRatio_provenance"] == "calculated")
        #expect(first["hipTurnBackswing (deg)"] == "43.5" && first["hipTurnBackswing_provenance"] == "estimated")
        #expect(first["headYawRange (deg)"] == "" && first["simulated"] == "true")
        #expect(rows[3][0] == b.id.uuidString)
    }

    @Test func jsonRoundTripsAndRawIsIncluded() async throws {
        struct Envelope: Decodable {
            struct Raw: Decodable { var sessionID: UUID; var source: SensorSource; var samples: [[Double]]; var wallClockOffset_s: Double? }
            struct Detection: Decodable { var detectionSensitivity: Double; var detectorTuning: [String: DetectorTuning] }
            var formatVersion: Int
            var device: String
            var system: String
            var detectionSettings: Detection
            var calibrations: [SensorCalibration]
            var sessions: [SessionRecord]
            var rawFields: [String]?
            var raw: [Raw]?
        }
        let store = try SwingStore(inMemory: true), session = makeSession()
        try await store.save(session)
        for source in [SensorSource.watch, .phone] {
            for i in [1, 0, 2, 0] { // one late, one repeated
                var batch = makeBatch(session.id, source, i, count: 1500)
                if source == .watch { batch.wallClockOffset = 1_700_000_000.25 }
                try await store.appendRaw(batch)
            }
        }
        var settings = UserSettings()
        settings.detectionSensitivity = 0.75
        settings.detectorTuning["full"] = DetectorTuning()
        settings.detectorTuning["full"]?.minimumPeakRatio = 1.5
        try await store.saveSettings(settings)
        let calibration = SensorCalibration(source: .phone, date: Date(timeIntervalSince1970: 5), addressAttitude: .identity,
                                            deviceToBody: .identity, gyroBias: [0.1, 0, 0], stillness: 0.02, quality: 0.9)
        try await store.saveCalibration(calibration)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let plain = try decoder.decode(Envelope.self, from: Data(contentsOf: await store.export(sessionIDs: [session.id], format: .json)))
        #expect(plain.formatVersion == 2 && plain.raw == nil && plain.sessions[0].swings.map(\.metrics) == session.swings.map(\.metrics))
        #expect(plain.sessions[0].events == session.events && plain.calibrations == [calibration])
        #expect(plain.detectionSettings.detectionSensitivity == 0.75 && plain.detectionSettings.detectorTuning == settings.detectorTuning)
        #expect(!plain.device.isEmpty && plain.system.contains("."))
        let full = try decoder.decode(Envelope.self, from: Data(contentsOf: await store.export(sessionIDs: [session.id], format: .jsonWithRaw)))
        #expect(full.raw?.map(\.source) == [.watch, .phone])
        #expect(full.raw?.allSatisfy { $0.samples.count == 4500 && $0.samples[0].count == full.rawFields?.count } == true)
        #expect(full.raw?[0].samples.map { $0[0] } == (0..<3).flatMap { makeBatch(session.id, .watch, $0, count: 1500).samples.map(\.timestamp) })
        #expect(full.raw?.map(\.wallClockOffset_s) == [1_700_000_000.25, nil])
        await #expect(throws: SwingError.self) { try await store.export(sessionIDs: [UUID()], format: .csv) }
    }

    @Test func rawCSVHasOneRowPerSample() async throws {
        let store = try SwingStore(inMemory: true), a = makeSession(start: 1_600_000_000), b = makeSession(), silent = makeSession()
        for session in [a, b, silent] { try await store.save(session) }
        for i in [1, 0, 2, 1] { try await store.appendRaw(makeBatch(a.id, .phone, i, count: 4_000)) }
        try await store.appendRaw(makeBatch(b.id, 0))
        let url = try await store.export(sessionIDs: [b.id, a.id, silent.id], format: .rawCSV)
        let rows = parse(try String(contentsOf: url, encoding: .utf8))
        #expect(rows.count == 1 + 12_000 + 10 && rows.allSatisfy { $0.count == 18 })
        #expect(rows[0].prefix(6) == ["session_id", "session_start", "session_simulated", "source", "timestamp_s", "qw"])
        #expect(rows[1..<12_001].allSatisfy { $0[0] == a.id.uuidString && $0[3] == "phone" })
        #expect(rows[1..<12_001].map { Double($0[4]) } == (0..<3).flatMap { makeBatch(a.id, $0, count: 4_000).samples.map(\.timestamp) })
        #expect(rows[12_001][0] == b.id.uuidString && rows[12_001].suffix(9) == ["0.0", "0.0", "0.0", "0.5", "0.0", "0.0", "0.0", "0.0", "-1.0"])
        await #expect(throws: SwingError.self) { try await store.export(sessionIDs: [silent.id], format: .rawCSV) }
    }
}
