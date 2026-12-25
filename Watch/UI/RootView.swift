import SwiftUI
import SwingCore

struct RootView: View {
    @Bindable var controller: WatchController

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

/// iPhone connection and undelivered recordings, as icon plus text.
struct LinkStatusView: View {
    let controller: WatchController

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(controller.isPhoneReachable ? "iPhone connected" : "iPhone not connected",
                  systemImage: controller.isPhoneReachable ? "iphone" : "iphone.slash")
                .foregroundStyle(controller.isPhoneReachable ? .primary : .secondary)
            // One or two batches are always in transit while recording.
            if controller.pendingCount > 2 || (controller.phase == .idle && controller.pendingCount > 0) {
                Label("Waiting to sync", systemImage: "arrow.triangle.2.circlepath")
                    .foregroundStyle(.secondary)
                    .accessibilityHint("Recorded motion is stored on this watch until your iPhone receives it")
            }
        }
        .font(.footnote)
    }
}
