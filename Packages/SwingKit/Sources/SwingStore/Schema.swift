import Foundation
import SwiftData
import SwingCore

/// A released schema version must never change: an existing store opens only if its models match one of these
/// exactly. To store something new, copy the newest version, add the field with a default, and append a stage.
enum StoreMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [StoreSchemaV1.self, StoreSchemaV2.self, StoreSchemaV3.self, StoreSchemaV4.self] }
    static var stages: [MigrationStage] {
        [.lightweight(fromVersion: StoreSchemaV1.self, toVersion: StoreSchemaV2.self),
         .lightweight(fromVersion: StoreSchemaV2.self, toVersion: StoreSchemaV3.self),
         .lightweight(fromVersion: StoreSchemaV3.self, toVersion: StoreSchemaV4.self)]
    }
}

typealias CurrentStoreSchema = StoreSchemaV4
typealias StoredSession = CurrentStoreSchema.StoredSession
typealias StoredSwing = CurrentStoreSchema.StoredSwing

/// Adds the marked starting direction.
/// Scalars are columns; nested value types are JSON blobs so that adding a metric needs no migration.
enum StoreSchemaV4: VersionedSchema {
    static let versionIdentifier = Schema.Version(4, 0, 0)
    static var models: [any PersistentModel.Type] { [StoredSession.self, StoredSwing.self] }

    @Model final class StoredSession {
        @Attribute(.unique) var id: UUID
        var startDate: Date
        var endDate: Date?
        var activeDuration: Double
        var club: String
        var sources: Data
        var isSimulated: Bool
        var insights: Data
        var notes: String
        var removedImpacts: [Double] = []
        /// nil in sessions recorded before events were kept.
        var events: Data?
        @Relationship(deleteRule: .cascade, inverse: \StoredSwing.session) var swings: [StoredSwing] = []

        init(id: UUID, startDate: Date) {
            self.id = id; self.startDate = startDate
            endDate = nil; activeDuration = 0; club = ""; sources = Data(); isSimulated = false
            insights = Data(); notes = ""
        }
    }

    @Model final class StoredSwing {
        var id: UUID
        var index: Int
        var date: Date
        var club: String
        var timeline: Data
        var metrics: Data
        var quality: Data
        var confidence: Double
        var isSimulated: Bool
        var isPracticeSwing: Bool
        var label: String?
        var path: Data?
        var hipTurn: Data?
        var startLine: String?
        var session: StoredSession?

        init(id: UUID) {
            self.id = id
            index = 0; date = .distantPast; club = ""; timeline = Data(); metrics = Data(); quality = Data()
            confidence = 0; isSimulated = false; isPracticeSwing = false
        }
    }
}

/// Adds the hip turn curve. Frozen.
enum StoreSchemaV3: VersionedSchema {
    static let versionIdentifier = Schema.Version(3, 0, 0)
    static var models: [any PersistentModel.Type] { [StoredSession.self, StoredSwing.self] }

    @Model final class StoredSession {
        @Attribute(.unique) var id: UUID
        var startDate: Date
        var endDate: Date?
        var activeDuration: Double
        var club: String
        var sources: Data
        var isSimulated: Bool
        var insights: Data
        var notes: String
        var removedImpacts: [Double] = []
        /// nil in sessions recorded before events were kept.
        var events: Data?
        @Relationship(deleteRule: .cascade, inverse: \StoredSwing.session) var swings: [StoredSwing] = []

        init(id: UUID, startDate: Date) {
            self.id = id; self.startDate = startDate
            endDate = nil; activeDuration = 0; club = ""; sources = Data(); isSimulated = false
            insights = Data(); notes = ""
        }
    }

    @Model final class StoredSwing {
        var id: UUID
        var index: Int
        var date: Date
        var club: String
        var timeline: Data
        var metrics: Data
        var quality: Data
        var confidence: Double
        var isSimulated: Bool
        var isPracticeSwing: Bool
        var label: String?
        var path: Data?
        var hipTurn: Data?
        var session: StoredSession?

        init(id: UUID) {
            self.id = id
            index = 0; date = .distantPast; club = ""; timeline = Data(); metrics = Data(); quality = Data()
            confidence = 0; isSimulated = false; isPracticeSwing = false
        }
    }
}

/// Adds detector events, swing labels and path sketches. Frozen.
enum StoreSchemaV2: VersionedSchema {
    static let versionIdentifier = Schema.Version(2, 0, 0)
    static var models: [any PersistentModel.Type] { [StoredSession.self, StoredSwing.self] }

    @Model final class StoredSession {
        @Attribute(.unique) var id: UUID
        var startDate: Date
        var endDate: Date?
        var activeDuration: Double
        var club: String
        var sources: Data
        var isSimulated: Bool
        var insights: Data
        var notes: String
        var removedImpacts: [Double] = []
        /// nil in sessions recorded before events were kept.
        var events: Data?
        @Relationship(deleteRule: .cascade, inverse: \StoredSwing.session) var swings: [StoredSwing] = []

        init(id: UUID, startDate: Date) {
            self.id = id; self.startDate = startDate
            endDate = nil; activeDuration = 0; club = ""; sources = Data(); isSimulated = false
            insights = Data(); notes = ""
        }
    }

    @Model final class StoredSwing {
        var id: UUID
        var index: Int
        var date: Date
        var club: String
        var timeline: Data
        var metrics: Data
        var quality: Data
        var confidence: Double
        var isSimulated: Bool
        var isPracticeSwing: Bool
        var label: String?
        var path: Data?
        var session: StoredSession?

        init(id: UUID) {
            self.id = id
            index = 0; date = .distantPast; club = ""; timeline = Data(); metrics = Data(); quality = Data()
            confidence = 0; isSimulated = false; isPracticeSwing = false
        }
    }
}

/// Written by version 0.1.0. Frozen.
enum StoreSchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)
    static var models: [any PersistentModel.Type] { [StoredSession.self, StoredSwing.self] }

    @Model final class StoredSession {
        @Attribute(.unique) var id: UUID
        var startDate: Date
        var endDate: Date?
        var activeDuration: Double
        var club: String
        var sources: Data
        var isSimulated: Bool
        var insights: Data
        var notes: String
        var removedImpacts: [Double] = []
        @Relationship(deleteRule: .cascade, inverse: \StoredSwing.session) var swings: [StoredSwing] = []

        init(id: UUID, startDate: Date) {
            self.id = id; self.startDate = startDate
            endDate = nil; activeDuration = 0; club = ""; sources = Data(); isSimulated = false
            insights = Data(); notes = ""
        }
    }

    @Model final class StoredSwing {
        var id: UUID
        var index: Int
        var date: Date
        var club: String
        var timeline: Data
        var metrics: Data
        var quality: Data
        var confidence: Double
        var isSimulated: Bool
        var isPracticeSwing: Bool
        var session: StoredSession?

        init(id: UUID) {
            self.id = id
            index = 0; date = .distantPast; club = ""; timeline = Data(); metrics = Data(); quality = Data()
            confidence = 0; isSimulated = false; isPracticeSwing = false
        }
    }
}

/// Array decoding that skips elements this version cannot read, such as a metric added by a newer one.
struct LossyArray<Element: Decodable>: Decodable {
    private struct Skipped: Decodable { init(from decoder: any Decoder) throws {} }
    var elements: [Element] = []
    init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        while !container.isAtEnd {
            if let element = try? container.decode(Element.self) { elements.append(element) }
            else { _ = try container.decode(Skipped.self) }
        }
    }
}
