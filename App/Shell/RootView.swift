import SwiftUI
import SwingAudio
import SwingSession
import UIKit

struct RootView: View {
    @Environment(PracticeController.self) private var controller
    @Environment(SessionLibrary.self) private var library
    @Environment(Router.self) private var router
    @Environment(Metronome.self) private var metronome
    @State private var isReady = false

    var body: some View {
        Group {
            if !isReady {
                ProgressView("Opening your swing library")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(CourseBackground())
            } else if !controller.settings.hasCompletedOnboarding {
                OnboardingView()
            } else {
                tabs
            }
        }
        .task {
            await controller.bootstrap()
            await LaunchOptions.apply(to: controller)
            controller.settings.metronome.follow(router.club.stroke)
            await library.reload(from: controller.store)
            isReady = true
        }
        .task(id: controller.storeRevision) { await library.reload(from: controller.store) }
        // The watch or a spoken club name can change the club too.
        .onChange(of: controller.isActive ? controller.session?.club : nil) { _, club in if let club { router.club = club } }
        .onChange(of: router.club) { _, club in controller.settings.metronome.follow(club.stroke) }
        .onChange(of: controller.settings.metronome) { _, settings in
            if metronome.isRunning { metronome.start(settings, volume: controller.settings.audio.volume) }
        }
        .onChange(of: controller.isActive || router.isCameraOpen, initial: true) { _, staysAwake in
            UIApplication.shared.isIdleTimerDisabled = staysAwake
        }
        .onChange(of: controller.state) { old, new in
            // Sessions can also start or stop from the watch, or stop themselves.
            if new == .recording, old == .starting { router.tab = .practice }
            if new == .idle, old == .stopping, let session = controller.session, session.endDate != nil {
                router.finishedSession = SessionLink(id: session.id)
                router.drill = nil
            }
        }
        .sensoryFeedback(trigger: metronome.lastBeat) { _, beat in
            guard controller.settings.metronome.hapticsEnabled else { return nil }
            return switch beat {
            case .takeaway: .impact(weight: .light)
            case .top: .impact(weight: .medium)
            case .impact: .impact(weight: .heavy)
            case nil: nil
            }
        }
        .rootErrorAlert()
    }

    private var tabs: some View {
        @Bindable var router = router
        return TabView(selection: $router.tab) {
            PracticeView().tabItem { Label("Practice", systemImage: "figure.golf") }.tag(AppTab.practice)
            HistoryView(mode: .progress).tabItem { Label("Progress", systemImage: "chart.xyaxis.line") }.tag(AppTab.progress)
            HistoryView(mode: .sessions).tabItem { Label("Sessions", systemImage: "clock.fill") }.tag(AppTab.sessions)
            SettingsView().tabItem { Label("Profile", systemImage: "person.crop.circle.fill") }.tag(AppTab.profile)
        }
        .shrinksTabBar()
        .sheet(item: $router.finishedSession) { link in
            NavigationStack {
                SessionSummaryView(sessionID: link.id)
                    .appDestinations()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { router.finishedSession = nil } }
                    }
            }
            .presentsErrors()
        }
    }
}

private extension View {
    /// The tab bar becomes one round button while scrolling down.
    @ViewBuilder func shrinksTabBar() -> some View {
        if #available(iOS 26, *) { tabBarMinimizeBehavior(.onScrollDown) } else { self }
    }
}
