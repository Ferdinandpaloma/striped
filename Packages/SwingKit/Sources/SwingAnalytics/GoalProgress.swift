import Foundation
import SwingCore

extension CoachingEngine {
    public func progress(for goal: PracticeGoal, sessions: [SessionRecord], settings: UserSettings) -> GoalProgress {
        GoalProgress(goal: goal, level: 1, isComplete: false, currentSet: [], requiredHits: 6, requirement: "")
    }
}
