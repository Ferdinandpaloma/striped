import Foundation
import SwingCore

/// What the Home and Lock Screen widgets show. The app writes it, the widget extension only reads it.
/// Holds real sessions only.
struct WidgetSnapshot: Codable, Equatable {
    struct Session: Codable, Equatable {
        var date: Date
        var clubName: String
        var swingCount: Int
        /// Average of the session's club. nil when no swing had a tempo.
        var tempoRatio: Double?
        /// Of the last swing that has one.
        var path: PathSketch?
    }
    struct Goal: Codable, Equatable {
        var title: String
        var level: Int
        var isComplete: Bool
        var currentSet: [Bool]
        var requiredHits: Int

        init(_ progress: GoalProgress) {
            title = progress.goal.kind.title
            level = progress.level
            isComplete = progress.isComplete
            currentSet = progress.currentSet
            requiredHits = progress.requiredHits
        }
        var hits: Int { currentSet.count { $0 } }
    }
    var session: Session?
    var goal: Goal?

    static let widgetKind = "LastSession"
    /// nil when the App Group is not available, for example with a signing profile that lacks it.
    private static var file: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.ferdinandpaloma.swingwright")?
            .appending(path: "widget-snapshot.json")
    }

    static func load() -> WidgetSnapshot? {
        guard let file, let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }

    /// Returns false when there is nowhere to write. Readable while the iPhone is locked, for the Lock Screen.
    func save() throws -> Bool {
        guard let file = Self.file else { return false }
        try JSONEncoder().encode(self).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return true
    }
}
