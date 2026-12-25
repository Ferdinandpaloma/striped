import HealthKit
import SwiftUI
import WatchKit

@main
struct SwingwrightWatchApp: App {
    @WKApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup { RootView(controller: .shared) }
    }
}

final class AppDelegate: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() {
        WatchController.shared.launch()
        #if DEBUG
        // simctl cannot tap, so automated checks start a labelled simulated session this way.
        if ProcessInfo.processInfo.arguments.contains("-simulatedSession") {
            WatchController.shared.useSimulation = true
            WatchController.shared.start()
        }
        #endif
    }

    func handle(_ workoutConfiguration: HKWorkoutConfiguration) { WatchController.shared.launchedByPhone() }

    func handleActiveWorkoutRecovery() { WatchController.shared.recoverSession() }
}
