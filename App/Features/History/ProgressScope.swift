import SwingCore

/// What a progress screen covers: every full swing together, or one club.
enum ProgressScope: Hashable, Identifiable {
    case fullSwings, club(Club)
    var id: Self { self }

    static let all = [fullSwings] + Club.allCases.map(club)
    var title: String {
        switch self {
        case .fullSwings: "All full swings"
        case .club(let club): club.displayName
        }
    }
    var stroke: StrokeType {
        switch self {
        case .fullSwings: .full
        case .club(let club): club.stroke
        }
    }
    func contains(_ club: Club) -> Bool {
        switch self {
        case .fullSwings: club.stroke == .full
        case .club(let own): own == club
        }
    }

    /// Finished sessions reduced to the swings in scope.
    func sessions(in sessions: [SessionRecord]) -> [SessionRecord] {
        sessions.compactMap { session in
            var session = session
            session.swings.removeAll { !contains($0.club) }
            return session.swings.isEmpty ? nil : session
        }
    }
}
