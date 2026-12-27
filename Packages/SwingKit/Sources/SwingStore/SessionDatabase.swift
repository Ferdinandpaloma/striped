import Foundation
import SwiftData
import SwingCore

@ModelActor
actor SessionDatabase {
    /// Every session once history has been read; decoding thousands of swings on each request is slow.
    /// This actor is the only writer.
    private var cache: [UUID: SessionRecord]?
    /// What the store holds for the session saved last. A session being recorded is saved after every swing, and
    /// only what changed since is written.
    private var lastSaved: SessionRecord?

    /// Core Data can crash when two stores with the same model are opened at the same moment.
    private static let opening = NSLock()

    static func makeContainer(url: URL?) throws -> ModelContainer {
        let schema = Schema(versionedSchema: CurrentStoreSchema.self)
        let configuration = if let url {
            ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        } else {
            ModelConfiguration(UUID().uuidString, schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        }
        return try opening.withLock { try ModelContainer(for: schema, migrationPlan: StoreMigrationPlan.self, configurations: configuration) }
    }

    func sessions() throws -> [SessionRecord] {
        let all: [UUID: SessionRecord]
        if let cache { all = cache } else {
            // Two plain fetches: going through the relationship reads the swings of each session separately, prefetched or not.
            let swings = Dictionary(grouping: try modelContext.fetch(FetchDescriptor<StoredSwing>())) { $0.session?.persistentModelID }
            let rows = try modelContext.fetch(FetchDescriptor<StoredSession>()).map { SessionRow($0, swings[$0.persistentModelID] ?? []) }
            all = Dictionary(uniqueKeysWithValues: Self.records(rows).map { ($0.id, $0) })
            cache = all
        }
        return all.values.sorted { $0.startDate > $1.startDate }
    }

    func session(id: UUID) throws -> SessionRecord? {
        try cache?[id] ?? stored(id).map { SessionRow($0, try swings(of: id)).record }
    }

    /// Newest first.
    func sessionIDs() throws -> [UUID] {
        try modelContext.fetch(FetchDescriptor<StoredSession>(sortBy: [SortDescriptor(\.startDate, order: .reverse)])).map(\.id)
    }

    func contains(_ id: UUID) throws -> Bool {
        try modelContext.fetchCount(FetchDescriptor<StoredSession>(predicate: #Predicate { $0.id == id })) > 0
    }

    /// Returns false, changing nothing, when the session exists.
    func insert(_ record: SessionRecord) throws -> Bool {
        guard try !contains(record.id) else { return false }
        try save(record)
        return true
    }

    func save(_ record: SessionRecord) throws {
        do {
            let model = try stored(record.id) ?? {
                let new = StoredSession(id: record.id, startDate: record.startDate)
                modelContext.insert(new)
                return new
            }()
            Self.set(model, \.startDate, record.startDate)
            Self.set(model, \.endDate, record.endDate)
            Self.set(model, \.activeDuration, record.activeDuration)
            Self.set(model, \.club, record.club.rawValue)
            Self.set(model, \.sources, try StoreJSON.encoder.encode(record.sources))
            Self.set(model, \.isSimulated, record.isSimulated)
            Self.set(model, \.insights, try StoreJSON.encoder.encode(record.insights))
            Self.set(model, \.notes, record.notes)
            Self.set(model, \.removedImpacts, record.removedImpacts)
            Self.set(model, \.events, try record.events.map(StoreJSON.encoder.encode))

            var changed = record.swings, rows: [StoredSwing] = []
            if let lastSaved, lastSaved.id == record.id {
                let before = Dictionary(lastSaved.swings.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                changed.removeAll { before[$0.id] == $0 }
                let touched = Array(Set(before.keys).subtracting(record.swings.map(\.id)).union(changed.map(\.id).filter { before[$0] != nil }))
                if !touched.isEmpty {
                    let id = record.id
                    rows = try modelContext.fetch(FetchDescriptor<StoredSwing>(predicate: #Predicate {
                        $0.session?.id == id && touched.contains($0.id)
                    }))
                }
            } else { rows = try swings(of: record.id) }
            var remaining = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for swing in changed {
                let row = remaining.removeValue(forKey: swing.id) ?? {
                    let new = StoredSwing(id: swing.id)
                    modelContext.insert(new)
                    new.session = model
                    return new
                }()
                Self.set(row, \.index, swing.index)
                Self.set(row, \.date, swing.date)
                Self.set(row, \.club, swing.club.rawValue)
                Self.set(row, \.timeline, try StoreJSON.encoder.encode(swing.timeline))
                Self.set(row, \.metrics, try StoreJSON.encoder.encode(swing.metrics))
                Self.set(row, \.quality, try StoreJSON.encoder.encode(swing.quality))
                Self.set(row, \.confidence, swing.confidence)
                Self.set(row, \.isSimulated, swing.isSimulated)
                Self.set(row, \.isPracticeSwing, swing.isPracticeSwing)
                Self.set(row, \.label, swing.label)
                Self.set(row, \.path, try swing.path.map(StoreJSON.encoder.encode))
                Self.set(row, \.hipTurn, try swing.hipTurn.map(StoreJSON.encoder.encode))
                Self.set(row, \.startLine, swing.startLine?.rawValue)
            }
            remaining.values.forEach { modelContext.delete($0) }
            try modelContext.save()
            cache?[record.id] = record
            lastSaved = record
        } catch {
            lastSaved = nil
            modelContext.rollback()
            throw error
        }
    }

    func delete(id: UUID?) throws {
        do {
            let doomed = if let id { try stored(id).map { [$0] } ?? [] } else { try modelContext.fetch(FetchDescriptor<StoredSession>()) }
            lastSaved = nil
            doomed.forEach { modelContext.delete($0) }
            try modelContext.save()
            if let id { cache?[id] = nil } else { cache = nil }
        } catch {
            lastSaved = nil
            modelContext.rollback()
            throw error
        }
    }

    private func swings(of session: UUID) throws -> [StoredSwing] {
        try modelContext.fetch(FetchDescriptor<StoredSwing>(predicate: #Predicate { $0.session?.id == session }))
    }

    private func stored(_ id: UUID) throws -> StoredSession? {
        var request = FetchDescriptor<StoredSession>(predicate: #Predicate { $0.id == id })
        request.fetchLimit = 1
        return try modelContext.fetch(request).first
    }

    private static func set<M: PersistentModel, V: Equatable>(_ model: M, _ path: ReferenceWritableKeyPath<M, V>, _ value: V) {
        if model[keyPath: path] != value { model[keyPath: path] = value }
    }

    /// Decoding is most of the work of reading a long history, so it is spread over the processor cores. Without
    /// suspending, because a save in between would be missing from the cache.
    private static func records(_ rows: [SessionRow]) -> [SessionRecord] {
        guard rows.count > 1 else { return rows.map(\.record) }
        return [SessionRecord](unsafeUninitializedCapacity: rows.count) { buffer, count in
            nonisolated(unsafe) let base = buffer.baseAddress! // each iteration writes its own element
            DispatchQueue.concurrentPerform(iterations: rows.count) { (base + $0).initialize(to: rows[$0].record) }
            count = rows.count
        }
    }
}

/// The columns of a session and its swings, free of the model context so that any thread can decode them.
private struct SessionRow: Sendable {
    private struct Swing: Sendable {
        var id: UUID, index: Int, date: Date, club: String, timeline: Data, metrics: Data, quality: Data
        var confidence: Double, isSimulated: Bool, isPracticeSwing: Bool, label: String?, path: Data?, hipTurn: Data?, startLine: String?
    }
    private let id: UUID, startDate: Date, endDate: Date?, activeDuration: Double, club: String, sources: Data
    private let isSimulated: Bool, insights: Data, notes: String, removedImpacts: [Double], events: Data?
    private let swings: [Swing]

    init(_ model: StoredSession, _ rows: [StoredSwing]) {
        id = model.id; startDate = model.startDate; endDate = model.endDate; activeDuration = model.activeDuration
        club = model.club; sources = model.sources; isSimulated = model.isSimulated; insights = model.insights
        notes = model.notes; removedImpacts = model.removedImpacts; events = model.events
        swings = rows.map {
            Swing(id: $0.id, index: $0.index, date: $0.date, club: $0.club, timeline: $0.timeline, metrics: $0.metrics,
                  quality: $0.quality, confidence: $0.confidence, isSimulated: $0.isSimulated,
                  isPracticeSwing: $0.isPracticeSwing, label: $0.label, path: $0.path, hipTurn: $0.hipTurn, startLine: $0.startLine)
        }
    }

    var record: SessionRecord {
        let club = Club(rawValue: club) ?? .iron
        let swings = swings.compactMap { row -> SwingRecord? in
            // Without its timeline a swing cannot be shown or matched on reanalysis.
            guard let timeline = try? StoreJSON.decoder.decode(SwingTimeline.self, from: row.timeline) else { return nil }
            return SwingRecord(id: row.id, sessionID: id, index: row.index, date: row.date,
                               club: Club(rawValue: row.club) ?? club, timeline: timeline, metrics: Self.list(row.metrics),
                               quality: Self.list(row.quality), confidence: row.confidence, isSimulated: row.isSimulated,
                               isPracticeSwing: row.isPracticeSwing, label: row.label, path: row.path.flatMap(Self.path),
                               hipTurn: row.hipTurn.flatMap(Self.hipTurn), startLine: row.startLine.flatMap(StartLine.init))
        }.sorted { ($0.index, $0.date) < ($1.index, $1.date) }
        return SessionRecord(id: id, startDate: startDate, endDate: endDate, activeDuration: activeDuration, club: club,
                             swings: swings, sources: Self.list(sources), isSimulated: isSimulated, insights: Self.list(insights),
                             notes: notes, removedImpacts: removedImpacts, events: events.map { Self.list($0) })
    }

    private static func list<T: Decodable>(_ data: Data) -> [T] {
        (try? StoreJSON.decoder.decode(LossyArray<T>.self, from: data).elements) ?? []
    }

    private static func hipTurn(_ data: Data) -> HipTurnCurve? {
        (try? StoreJSON.decoder.decode(HipTurnCurve.self, from: data)).flatMap { HipTurnCurve(degrees: $0.degrees) }
    }

    /// Built again, because decoding does not check the point count and indices that drawing relies on.
    private static func path(_ data: Data) -> PathSketch? {
        guard let stored = try? StoreJSON.decoder.decode(PathSketch.self, from: data) else { return nil }
        return PathSketch(x: stored.x, y: stored.y, top: stored.top, impact: stored.impact)
    }
}
