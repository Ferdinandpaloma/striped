import SwiftUI
import SwingCore

struct RootView: View {
    @Bindable var controller: WatchController
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            switch controller.phase {
            case .idle: StartView(controller: controller)
            case _ where controller.isCalibrating: CalibrationView()
            case .starting: ProgressView("Starting…")
            case .stopping: ProgressView(controller.pendingCount > 0 ? "Sending to iPhone…" : "Finishing…")
            case .recording, .paused: LiveView(controller: controller)
            }
        }
        .alert("Swingwright", isPresented: Binding(get: { controller.alertMessage != nil },
                                                   set: { if !$0 { controller.alertMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(controller.alertMessage ?? "")
        }
        .task { await controller.requestPermissions() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { controller.refreshPermissions() } }
    }
}

private struct CalibrationView: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "figure.stand").font(.largeTitle).foregroundStyle(.green)
            Text("Calibrating").font(.headline)
            Text("Hold your address position").font(.footnote).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .combine)
    }
}

struct StartView: View {
    @Bindable var controller: WatchController

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 8) {
                    Picker("Club", selection: $controller.club) {
                        ForEach(Club.allCases) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.navigationLink)

                    Button { controller.start() } label: {
                        Label("Start", systemImage: "figure.golf")
                            .font(.title3.bold())
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .foregroundStyle(.black)
                    .disabled(!controller.canStart)
                    .accessibilityHint("Starts recording swings with \(controller.club.displayName)")

                    if !controller.isMotionAvailable {
                        Label("Motion unavailable on this device", systemImage: "sensor.tag.radiowaves.forward")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if controller.isSimulationAvailable, !controller.isMotionAvailable || controller.useSimulation {
                        Toggle("Simulated motion", isOn: $controller.useSimulation)
                        if controller.useSimulation {
                            Text("Demo data only. It is not saved or sent to your iPhone.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    LinkStatusView(controller: controller)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                }
            }
            .navigationTitle("Swingwright")
        }
    }
}

/// iPhone connection plus the current notice with what it means, as icon and text.
struct LinkStatusView: View {
    let controller: WatchController

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(controller.isPhoneReachable ? "iPhone connected" : "iPhone not in reach",
                  systemImage: controller.isPhoneReachable ? "iphone" : "iphone.slash")
                .foregroundStyle(controller.isPhoneReachable ? .primary : .secondary)
            if let notice = controller.notice {
                Label(notice.title, systemImage: notice.symbol).foregroundStyle(notice.isProblem ? .orange : .primary)
                Text(notice.explanation).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.footnote)
    }
}

extension WatchNotice {
    /// Fits one line under the live figures.
    var title: String {
        switch self {
        case .motionDenied: "Motion access is off"
        case .noMotion: "No motion data"
        case .wristMustStayRaised: "Keep wrist raised"
        case .savingOnWatch: "Saving on watch"
        case .sending: "Sending to iPhone"
        }
    }
    var symbol: String {
        switch self {
        case .motionDenied: "hand.raised.fill"
        case .noMotion: "exclamationmark.triangle.fill"
        case .wristMustStayRaised: "exclamationmark.triangle.fill"
        case .savingOnWatch: "applewatch"
        case .sending: "arrow.triangle.2.circlepath"
        }
    }
    var isProblem: Bool {
        switch self {
        case .motionDenied, .noMotion, .wristMustStayRaised: true
        case .savingOnWatch, .sending: false
        }
    }
    var explanation: String {
        switch self {
        case .motionDenied: "Turn it on in Settings › Privacy & Security › Motion & Fitness."
        case .noMotion: "The watch sensors sent nothing for a few seconds. If this stays, end the session and restart your watch."
        case .wristMustStayRaised: "Without a running workout, recording stops when your wrist drops. Allow workouts for Swingwright in Settings › Health › Apps."
        case .savingOnWatch: "Swings are kept here and sent when your iPhone is back in reach."
        case .sending: "Recorded motion stays on this watch until your iPhone has it."
        }
    }
}
