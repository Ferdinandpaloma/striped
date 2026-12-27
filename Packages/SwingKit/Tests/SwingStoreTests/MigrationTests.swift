import Foundation
import Testing
import SwingCore
@testable import SwingStore

@Suite struct MigrationTests {
    private func place(_ store: Data, in folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try store.write(to: folder.appending(path: "Sessions.store"))
    }

    @Test func storeFromTheFirstVersionKeepsEverything() async throws {
        let folder = TemporaryFolder()
        try place(StoreFixtures.version010, in: folder.url)
        let old = try JSONDecoder().decode([SessionRecord].self, from: StoreFixtures.version010Sessions)
        #expect(old.map(\.swings.count) == [4, 0, 4] && old[0].removedImpacts == [12.5, 77.25])
        for _ in 0..<2 { // the second launch finds a store that is already migrated
            let store = try SwingStore(directory: folder.url)
            #expect(try await store.sessions() == old.reversed())
        }
        // New fields can be written to old sessions and survive the next launch.
        var changed = old[0]
        changed.swings[0].label = "7 iron"
        changed.swings[1].path = PathSketch(x: [0, -1, 0.5, 1], y: [0, 1, 0, 1], top: 1, impact: 2)
        changed.events = [DetectionEvent(time: 1, source: .watch, kind: .detected)]
        try await SwingStore(directory: folder.url).save(changed)
        #expect(try await SwingStore(directory: folder.url).sessions() == [old[2], old[1], changed])
    }

    @Test func storeFromTheSecondVersionKeepsEverything() async throws {
        let folder = TemporaryFolder()
        try place(StoreFixtures.schema2, in: folder.url)
        let old = try JSONDecoder().decode([SessionRecord].self, from: StoreFixtures.schema2Sessions)
        #expect(old.map(\.swings.count) == [3, 0] && old[0].events?.count == 1 && old[0].swings.allSatisfy { $0.path != nil && $0.hipTurn == nil })
        for _ in 0..<2 { #expect(try await SwingStore(directory: folder.url).sessions() == old) }
        var changed = old[0]
        changed.swings[1].hipTurn = HipTurnCurve(degrees: (0..<32).map { -Float($0) })
        try await SwingStore(directory: folder.url).save(changed)
        #expect(try await SwingStore(directory: folder.url).sessions() == [changed, old[1]])
    }

    @Test func storeFromTheThirdVersionKeepsEverything() async throws {
        let folder = TemporaryFolder()
        try place(StoreFixtures.schema3, in: folder.url)
        let old = try JSONDecoder().decode([SessionRecord].self, from: StoreFixtures.schema3Sessions)
        #expect(old.map(\.swings.count) == [3, 0] && old[0].swings.allSatisfy { $0.hipTurn != nil && $0.startLine == nil })
        for _ in 0..<2 { #expect(try await SwingStore(directory: folder.url).sessions() == old) }
        var changed = old[0]
        for (i, line) in StartLine.allCases.enumerated() { changed.swings[i].startLine = line }
        try await SwingStore(directory: folder.url).save(changed)
        #expect(try await SwingStore(directory: folder.url).sessions() == [changed, old[1]])
    }

    /// The file on disk after a failed attempt to open it must be the file that was there before.
    private func expectRefusalWithoutLoss(_ folder: URL) throws {
        let file = folder.appending(path: "Sessions.store"), before = try Data(contentsOf: file)
        for _ in 0..<2 {
            do {
                _ = try SwingStore(directory: folder)
                Issue.record("expected an error")
            } catch let error as SwingError {
                #expect(error.errorDescription?.contains("practice history could not be opened") == true)
            }
        }
        #expect(try Data(contentsOf: file) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".store") } == ["Sessions.store"])
    }

    @Test func damagedStoreIsReportedAndLeftAlone() throws {
        let folder = TemporaryFolder()
        try place(Data(repeating: 0x5A, count: 50_000), in: folder.url)
        try expectRefusalWithoutLoss(folder.url)
    }

    @Test func storeFromANewerVersionIsReportedAndLeftAlone() throws {
        let folder = TemporaryFolder()
        try place(StoreFixtures.newerVersion, in: folder.url)
        try expectRefusalWithoutLoss(folder.url)
    }

    @Test func valuesThatAreNotNumbersDoNotBlockSaving() async throws {
        let folder = TemporaryFolder()
        var session = makeSession()
        session.swings[1].metrics[0].value = .nan
        session.swings[1].quality[0].largestGap = .infinity
        try await SwingStore(directory: folder.url).save(session)
        let loaded = try #require(try await SwingStore(directory: folder.url).session(id: session.id))
        #expect(loaded.swings.count == 3 && loaded.swings[1].metrics[0].value.isNaN && loaded.swings[1].quality[0].largestGap == .infinity)
    }
}
