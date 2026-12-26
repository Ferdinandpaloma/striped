import Foundation
import SwiftData
import SwingCore

@ModelActor
actor SessionDatabase {
    /// Every session once history has been read; decoding thousands of swings on each request is slow.
    /// This actor is the only writer.
    private var cache: [UUID: SessionRecord]?

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys // stable bytes, so unchanged values are not rewritten
        // One value that is not a number must not keep a whole session from being saved.
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return decoder
    }()

    static func makeContainer(url: URL?) throws -> ModelContainer {
        let schema = Schema(versionedSchema: CurrentStoreSchema.self)
        let configuration = if let url {
            ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        } else {
            ModelConfiguration(UUID().uuidString, schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        }
        return try ModelContainer(for: schema, migrationPlan: StoreMigrationPlan.self, configurations: configuration)
    }

    func sessions() throws -> [SessionRecord] {
        let all: [UUID: SessionRecord]
        if let cache { all = cache } else {
            var request = FetchDescriptor<StoredSession>()
            request.relationshipKeyPathsForPrefetching = [\.swings]
            all = Dictionary(uniqueKeysWithValues: try modelContext.fetch(request).map { ($0.id, Self.record($0)) })
            cache = all
        }
        return all.values.sorted { $0.startDate > $1.startDate }
    }

    func session(id: UUID) throws -> SessionRecord? { try cache?[id] ?? stored(id).map(Self.record) }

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
            Self.set(model, \.sources, try Self.encoder.encode(record.sources))
            Self.set(model, \.isSimulated, record.isSimulated)
            Self.set(model, \.insights, try Self.encoder.encode(record.insights))
            Self.set(model, \.notes, record.notes)
            Self.set(model, \.removedImpacts, record.removedImpacts)
            Self.set(model, \.events, try record.events.map(Self.encoder.encode))

            var remaining = Dictionary(model.swings.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for swing in record.swings {
                let row = remaining.removeValue(forKey: swing.id) ?? {
                    let new = StoredSwing(id: swing.id)
                    modelContext.insert(new)
                    new.session = model
                    return new
                }()
                Self.set(row, \.index, swing.index)
                Self.set(row, \.date, swing.date)
                Self.set(row, \.club, swing.club.rawValue)
                Self.set(row, \.timeline, try Self.encoder.encode(swing.timeline))
                Self.set(row, \.metrics, try Self.encoder.encode(swing.metrics))
                Self.set(row, \.quality, try Self.encoder.encode(swing.quality))
                Self.set(row, \.confidence, swing.confidence)
                Self.set(row, \.isSimulated, swing.isSimulated)
                Self.set(row, \.isPracticeSwing, swing.isPracticeSwing)
                Self.set(row, \.label, swing.label)
                Self.set(row, \.path, try swing.path.map(Self.encoder.encode))
            }
            for removed in remaining.values {
                model.swings.removeAll { $0.id == removed.id }
                modelContext.delete(removed)
            }
            try modelContext.save()
            cache?[record.id] = record
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    func delete(id: UUID?) throws {
        do {
            let doomed = if let id { try stored(id).map { [$0] } ?? [] } else { try modelContext.fetch(FetchDescriptor<StoredSession>()) }
            doomed.forEach { modelContext.delete($0) }
            try modelContext.save()
            if let id { cache?[id] = nil } else { cache = nil }
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    private func stored(_ id: UUID) throws -> StoredSession? {
        var request = FetchDescriptor<StoredSession>(predicate: #Predicate { $0.id == id })
        request.fetchLimit = 1
        return try modelContext.fetch(request).first
    }

    private static func set<M: PersistentModel, V: Equatable>(_ model: M, _ path: ReferenceWritableKeyPath<M, V>, _ value: V) {
        if model[keyPath: path] != value { model[keyPath: path] = value }
    }

    private static func list<T: Decodable>(_ data: Data) -> [T] {
        (try? decoder.decode(LossyArray<T>.self, from: data).elements) ?? []
    }

    /// Built again, because decoding does not check the point count and indices that drawing relies on.
    private static func path(_ data: Data) -> PathSketch? {
        guard let stored = try? decoder.decode(PathSketch.self, from: data) else { return nil }
        return PathSketch(x: stored.x, y: stored.y, top: stored.top, impact: stored.impact)
    }

    private static func record(_ model: StoredSession) -> SessionRecord {
        let club = Club(rawValue: model.club) ?? .iron
        let swings = model.swings.compactMap { row -> SwingRecord? in
            // Without its timeline a swing cannot be shown or matched on reanalysis.
            guard let timeline = try? decoder.decode(SwingTimeline.self, from: row.timeline) else { return nil }
            return SwingRecord(id: row.id, sessionID: model.id, index: row.index, date: row.date,
                               club: Club(rawValue: row.club) ?? club, timeline: timeline, metrics: list(row.metrics),
                               quality: list(row.quality), confidence: row.confidence, isSimulated: row.isSimulated,
                               isPracticeSwing: row.isPracticeSwing, label: row.label,
                               path: row.path.flatMap(path))
        }.sorted { ($0.index, $0.date) < ($1.index, $1.date) }
        return SessionRecord(id: model.id, startDate: model.startDate, endDate: model.endDate,
                             activeDuration: model.activeDuration, club: club, swings: swings,
                             sources: list(model.sources), isSimulated: model.isSimulated,
                             insights: list(model.insights), notes: model.notes, removedImpacts: model.removedImpacts,
                             events: model.events.map { list($0) })
    }
}
