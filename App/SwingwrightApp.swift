import SwiftUI
import UIKit
#if DEBUG
import SwingAnalytics
import SwingAudio
import SwingSession
import SwingSimulation
import SwingStore
#endif

@main
struct SwingwrightApp: App {
    @State private var launch = Launch()

    init() {
        let base = UIFontDescriptor.preferredFontDescriptor(withTextStyle: .largeTitle).addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: UIFont.Weight.semibold]])
        UINavigationBar.appearance().largeTitleTextAttributes = [.font: UIFont(descriptor: base.withDesign(.serif) ?? base, size: 0), .foregroundColor: UIColor(Palette.ink)]
    }

    var body: some Scene {
        WindowGroup {
            Group {
                switch launch.result {
                case .success(let environment):
                    RootView()
                        .environment(environment.controller)
                        .environment(environment.metronome)
                        .environment(launch.library)
                        .environment(launch.router)
                case .failure(let error):
                    RecoveryView(message: error.localizedDescription) { launch.retry() }
                }
            }
            .tint(Palette.persimmon)
        }
    }
}

@MainActor @Observable
final class Launch {
    private(set) var result: Result<AppEnvironment, any Error>
    let library = SessionLibrary()
    let router = Router()
    @ObservationIgnored private var activities: PracticeActivityManager?
    @ObservationIgnored private var widgets: WidgetSnapshotWriter?

    init() {
        result = Result { try Self.environment() }
        connect()
    }

    func retry() {
        result = Result { try Self.environment() }
        connect()
    }

    private static func environment() throws -> AppEnvironment {
        #if DEBUG
        if LaunchOptions.has("-sampleCoach") {
            return AppEnvironment(
                controller: PracticeController(store: try SwingStore(), analyzer: SwingAnalyzer(), coach: SampleCoach(), feedback: nil,
                                               sources: [], simulatedSources: SimulatedSensors.makeSources()),
                metronome: Metronome())
        }
        #endif
        return try AppEnvironment.live()
    }

    private func connect() {
        guard case .success(let environment) = result else { return }
        activities = PracticeActivityManager(controller: environment.controller)
        widgets = WidgetSnapshotWriter(controller: environment.controller)
        // The watch can launch the app in the background, where no view appears to do this.
        Task { await environment.controller.bootstrap() }
    }
}

/// Shown when local storage cannot be opened.
struct RecoveryView: View {
    let message: String
    let retry: () -> Void
    var body: some View {
        Page {
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: "externaldrive.badge.exclamationmark").font(.largeTitle)
                    .foregroundStyle(Palette.persimmon).accessibilityHidden(true)
                Text("Your swing library could not be opened").font(.figureLarge).foregroundStyle(Palette.ink)
                Text("Your recordings have not been deleted. This usually happens when the iPhone is out of storage or was locked during an update.")
                    .foregroundStyle(Palette.inkSecondary)
            }
            .padding(.top, 48)
            Card {
                Text("What to try").font(.cardHeading)
                Label("Free up some storage in the Settings app.", systemImage: "internaldrive")
                Label("Restart your iPhone, then open Swingwright again.", systemImage: "power")
            }
            Button("Try again", action: retry).buttonStyle(PrimaryButtonStyle())
            Text("Details: \(message)").font(.footnote).foregroundStyle(Palette.inkSecondary).textSelection(.enabled)
        }
    }
}

#Preview { RecoveryView(message: "The file could not be opened.") {} }
