import ActivityKit
import Foundation
import SwingCore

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
        // Optional, so an activity started by an earlier version still decodes. With a full path and set a state
        // is about 1 KB; the system allows 4 KB.
        /// Estimated hand path of the latest swing.
        var path: PathSketch?
        /// Current set of ten for the golfer's goal.
        var goalSet: [Bool]?
        var goalRequiredHits: Int?
        var goalTitle: String?
    }
    var isSimulated: Bool
}
