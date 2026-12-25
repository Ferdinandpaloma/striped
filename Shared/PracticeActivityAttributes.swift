import ActivityKit
import Foundation

struct PracticeActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var swingCount: Int
        var tempoRatio: Double?
        var isPaused: Bool
        /// Start date adjusted for pauses, for a self-updating timer.
        var timerStart: Date
    }
    var clubName: String
    var isSimulated: Bool
}
