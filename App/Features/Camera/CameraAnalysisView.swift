import SwiftUI
import SwingCamera
import SwingCore
import SwingSession

/// Entry point of camera mode: the phone stands on a tripod and estimates body pose from video.
struct CameraAnalysisView: View {
    @State private var model = CameraModel()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @Environment(Router.self) private var router
    @Environment(PracticeController.self) private var controller

    var body: some View {
        content
            .navigationTitle("Camera mode")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                configure()
                model.appear()
                router.isCameraOpen = true
            }
            .onDisappear {
                model.disappear()
                router.isCameraOpen = false
            }
            .onChange(of: controller.settings.heightInches) { configure() }
            .onChange(of: controller.settings.handedness) { configure() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { model.appear() } else if phase == .background { model.disappear() }
            }
            .alert("Camera mode", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.message ?? "")
            }
    }

    private func configure() {
        model.configure(heightInches: controller.settings.heightInches, handedness: controller.settings.handedness)
    }

    @ViewBuilder private var content: some View {
        switch model.stage {
        case .checking:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).background(CourseBackground())
        case .needsPermission:
            CameraNotice(title: "Film your swing", message: "See how far your hips slide and how your body angles change. Pose is estimated on this iPhone, and video is never saved.", showsPlacement: true) {
                Button("Allow camera") { Task { await model.requestPermission() } }.buttonStyle(PrimaryButtonStyle())
            }
        case .denied:
            CameraNotice(title: "Camera access is off", message: "Turn on Camera for Swingwright in Settings to use camera mode.") {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(PrimaryButtonStyle())
            }
        case .unavailable:
            CameraNotice(title: "No camera available", message: "Camera mode needs an iPhone with a back camera.") { EmptyView() }
        case .live, .countdown, .recording, .measuring:
            LiveCameraView(model: model)
        case .review:
            if let take = model.take {
                TakeReviewView(take: take, sways: model.sways, latest: model.latestSway, needsHeight: model.heightInches == nil,
                               handedness: model.handedness, onRemove: { model.removeSway(id: $0) }, onRecordAgain: { model.discardTake() })
            }
        }
    }
}

/// Shown instead of the picture while there is none.
private struct CameraNotice<Actions: View>: View {
    let title: String
    let message: String
    var showsPlacement = false
    @ViewBuilder let actions: Actions

    var body: some View {
        Page {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeading(title)
                Card { Text(message).foregroundStyle(Palette.ink) }
            }
            if showsPlacement { PlacementCard() }
            actions
        }
    }
}

private struct PlacementCard: View {
    private static let steps = ["Put the iPhone on a tripod, straight in front of the ball and facing your chest.",
                                "Set it at hip height, and level.",
                                "Move it back until your whole body is in view."]
    var body: some View {
        Card {
            Text("Where to put the iPhone").font(.cardHeading).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
            ForEach(Self.steps, id: \.self) { step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("•").accessibilityHidden(true)
                    Text(step)
                }
                .font(.subheadline).foregroundStyle(Palette.ink)
            }
        }
    }
}

private struct LiveCameraView: View {
    let model: CameraModel
    @Environment(PracticeController.self) private var controller

    var body: some View {
        ZStack {
            Color.black
            CameraPreview(model: model, position: model.position)
            if let pose = model.overlayPose { SkeletonView(frame: pose) }
            if case .countdown(let remaining) = model.stage {
                Text(remaining, format: .number)
                    .font(.display(160))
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
        if model.stage == .measuring { return ("Measuring your swing", "ruler") }
        if model.stage == .recording {
            return model.isReadyToSwing ? ("Swing when ready", "figure.golf") : ("Stand up tall", "figure.stand")
        }
        return model.isBodyVisible ? ("Body in view", "checkmark.circle.fill")
            : ("Step back until your whole body is in view", "figure.stand")
    }

    private var controls: some View {
        @Bindable var controller = controller
        return VStack(spacing: 12) {
            Label(hint.text, systemImage: hint.icon).font(.headline).foregroundStyle(Palette.ink)
            switch model.stage {
            case .live:
                Text("Place the iPhone straight in front of the ball, facing your chest, at hip height.")
                    .font(.subheadline).foregroundStyle(Palette.inkSecondary).multilineTextAlignment(.center)
                if model.heightInches == nil {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Your height").font(.cardHeading).foregroundStyle(Palette.ink)
                            Text("Needed to show hip sway in inches").font(.footnote).foregroundStyle(Palette.inkSecondary)
                        }
                        .accessibilityElement(children: .combine)
                        Spacer(minLength: 8)
                        HeightPicker(selection: $controller.settings.heightInches).labelsHidden()
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Palette.card, in: .rect(cornerRadius: 16))
                }
                Button("Record a swing") { model.startTake() }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(model.interruption != nil)
                    .accessibilityHint("Starts after \(CameraModel.countdownSeconds) seconds. A voice tells you when to stand tall and when to swing.")
            case .measuring:
                ProgressView().frame(minHeight: 50)
            default:
                Button(model.stage == .recording ? "Stop" : "Cancel", role: .cancel) { model.stopTake() }
                    .buttonStyle(SecondaryButtonStyle())
            }
            Text("Estimated from the picture. Video is not saved.").font(.footnote).foregroundStyle(Palette.inkSecondary)
        }
        .padding()
        .frame(maxWidth: .infinity)
        .background(Palette.canvas)
    }
}
