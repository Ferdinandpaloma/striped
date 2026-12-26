import Foundation
import SwingAnalytics
import SwingAudio
import SwingCore
import SwingSensors
import SwingSession
import SwingSimulation
import SwingStore

/// Composition root.
@MainActor
struct AppEnvironment {
    let controller: PracticeController
    let metronome: Metronome

    static func live() throws -> AppEnvironment {
        AppEnvironment(
            controller: PracticeController(
                store: try SwingStore(), analyzer: SwingAnalyzer(), coach: CoachingEngine(), feedback: FeedbackEngine(),
                labels: ShotLabelListener(),
                sources: HardwareSensors.makeSources(), simulatedSources: SimulatedSensors.makeSources()),
            metronome: Metronome())
    }
}
