import SwiftUI
import SwingCamera
import SwingSession

/// Entry point of camera mode: the phone stands on a tripod and estimates body pose from video.
struct CameraAnalysisView: View {
    @State private var model = CameraModel()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @Environment(PracticeController.self) private var controller

    var body: some View {
        content
            .navigationTitle("Camera mode")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                model.appear()
                // Nobody touches the screen while the phone stands on a tripod.
                UIApplication.shared.isIdleTimerDisabled = true
            }
            .onDisappear {
                model.disappear()
                UIApplication.shared.isIdleTimerDisabled = controller.isActive
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { model.appear() } else if phase == .background { model.disappear() }
            }
            .alert("Camera mode", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.message ?? "")
            }
    }

    @ViewBuilder private var content: some View {
        switch model.stage {
        case .checking:
            ProgressView()
        case .needsPermission:
            ContentUnavailableView {
                Label("See your body angles", systemImage: "figure.golf")
            } description: {
                Text("Stand the phone on a tripod so it sees you from head to feet. Pose is estimated on this iPhone and video is never saved.")
            } actions: {
                Button("Allow camera") { Task { await model.requestPermission() } }.buttonStyle(.borderedProminent)
            }
        case .denied:
            ContentUnavailableView {
                Label("Camera access is off", systemImage: "video.slash")
            } description: {
                Text("Turn on Camera for Swingwright in Settings to use camera mode.")
            } actions: {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(.borderedProminent)
            }
        case .unavailable:
            ContentUnavailableView("No camera available", systemImage: "video.slash",
                                   description: Text("Camera mode needs an iPhone with a back camera."))
        case .live, .countdown, .recording:
            LiveCameraView(model: model)
        case .review:
            if let take = model.take { TakeReviewView(take: take) { model.discardTake() } }
        }
    }
}

private struct LiveCameraView: View {
    let model: CameraModel

    var body: some View {
        ZStack {
            Color.black
            CameraPreview(model: model, position: model.position)
            if let pose = model.overlayPose { SkeletonView(frame: pose) }
            if case .countdown(let remaining) = model.stage {
                Text(remaining, format: .number)
                    .font(.system(size: 160, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .shadow(radius: 8)
                    .accessibilityLabel("Recording in \(remaining)")
            }
        }
        .ignoresSafeArea(edges: .horizontal)
        .safeAreaInset(edge: .bottom) { controls }
        .toolbar {
            if model.canSwitchCamera {
                Button("Switch camera", systemImage: "arrow.triangle.2.circlepath.camera") { model.switchCamera() }
                    .disabled(model.stage != .live)
            }
        }
    }

    private var hint: (text: String, icon: String) {
        if let reason = model.interruption { return (reason, "pause.circle") }
        if model.stage == .recording { return ("Recording poses. Swing now.", "record.circle") }
        return model.isBodyVisible ? ("Body in view", "checkmark.circle.fill")
            : ("Step back until your whole body is in view", "figure.stand")
    }

    private var controls: some View {
        VStack(spacing: 12) {
            Label(hint.text, systemImage: hint.icon).font(.headline)
            if model.stage == .live {
                Button { model.startTake() } label: {
                    Label("Record a swing", systemImage: "record.circle").frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.interruption != nil)
                .accessibilityHint("Starts after \(CameraModel.countdownSeconds) seconds and records for \(Int(CameraModel.takeSeconds)) seconds")
            } else {
                Button(role: .cancel) { model.stopTake() } label: {
                    Text(model.stage == .recording ? "Stop" : "Cancel").frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.bordered)
            }
            Text("Estimates in the camera's image plane. Video is not saved.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity)
        .background(.regularMaterial)
    }
}
