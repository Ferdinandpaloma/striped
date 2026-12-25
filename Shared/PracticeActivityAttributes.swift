import ActivityKit
import Foundation

struct PracticeActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var clubName: String
        var swingCount: Int
        var tempoRatio: Double?
        /// nil when there is no tempo to judge.
        var isOnTarget: Bool?
        var isPaused: Bool
        /// Start date adjusted for pauses, for a self-updating timer.
        var timerStart: Date
        /// Active seconds when this state was made; shown while paused.
        var elapsed: TimeInterval
    }
    var isSimulated: Bool
}
