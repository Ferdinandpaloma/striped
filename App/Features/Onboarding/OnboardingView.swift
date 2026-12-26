import SwiftUI
import SwingCore
import SwingSession

struct OnboardingView: View {
    enum Step: Int, CaseIterable { case welcome, golfer, watch, phone, headphones, permissions, calibrate }

    @Environment(PracticeController.self) private var controller
    @Environment(Router.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSize
    @State private var step = LaunchOptions.onboardingStep.flatMap(Step.init) ?? .welcome
    @State private var isPreparing = false
    @State private var hasPrepared = false
    @State private var calibrating: SensorSource?

    var body: some View {
        VStack(spacing: 0) {
            if step != .welcome { header }
            Page(spacing: 20) {
                switch step {
                case .welcome: welcome
                case .golfer: golfer
                case .watch: watch
                case .phone: phone
                case .headphones: headphones
                case .permissions: permissions
                case .calibrate: calibrate
                }
            }
            .id(step)
            footer
        }
        .background(Palette.canvas.ignoresSafeArea())
        .sheet(item: $calibrating) { CalibrationView(source: $0) }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button { go(-1) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                .accessibilityLabel("Back")
            ProgressView(value: Double(step.rawValue), total: Double(Step.allCases.count - 1))
                .accessibilityLabel("Setup progress")
                .accessibilityValue("Step \(step.rawValue) of \(Step.allCases.count - 1)")
        }
        .padding(.leading, 6).padding(.trailing, 20)
    }

    private var footer: some View {
        VStack(spacing: 10) {
            switch step {
            case .welcome:
                Button("Set up my sensors") { go(1) }.buttonStyle(PrimaryButtonStyle())
                Button("Try with simulated sensors") {
                    controller.setSimulated(true)
                    finish(tab: .practice)
                }
                .buttonStyle(SecondaryButtonStyle())
            case .permissions:
                Button {
                    if hasPrepared { go(1) } else { prepare() }
                } label: {
                    if isPreparing { ProgressView().tint(Palette.onPersimmon) } else { Text(hasPrepared ? "Continue" : "Allow access") }
                }
                .buttonStyle(PrimaryButtonStyle()).disabled(isPreparing)
                if !hasPrepared { Button("Not now") { go(1) }.frame(minHeight: 44) }
            case .calibrate:
                Button("Finish setup") { finish(tab: .home) }.buttonStyle(PrimaryButtonStyle())
            default:
                Button("Continue") { go(1) }.buttonStyle(PrimaryButtonStyle())
            }
        }
        .frame(maxWidth: 668)
        .padding(16)
    }

    private func go(_ delta: Int) {
        guard let next = Step(rawValue: step.rawValue + delta) else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { step = next }
    }

    private func finish(tab: AppTab) {
        router.tab = tab
        controller.settings.hasCompletedOnboarding = true
    }

    private func prepare() {
        isPreparing = true
        Task {
            await controller.prepareDevices()
            isPreparing = false
            hasPrepared = true
        }
    }

    // MARK: Steps

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 18) {
            TempoBar(backswing: 3, downswing: 1, height: 22).padding(.top, 56)
            TempoLegend()
            Text("See the timing in your golf swing").font(.figureLarge).foregroundStyle(Palette.ink)
                .accessibilityAddTraits(.isHeader)
            Text("Swingwright uses motion from your Apple Watch, headphones and iPhone to measure tempo, head movement and hip turn on every swing.")
                .font(.title3).foregroundStyle(Palette.inkSecondary)
            Text("Everything is free, and your recordings stay on your devices. You don’t need an account.")
                .foregroundStyle(Palette.inkSecondary)
        }
    }

    private var golfer: some View {
        @Bindable var controller = controller
        return VStack(alignment: .leading, spacing: 20) {
            SectionHeading("Which way do you play?", detail: "This decides which arm leads and which way a turn counts as a backswing.")
            ChoiceList(selection: Binding(
                get: { controller.settings.handedness },
                set: { controller.settings.handedness = $0; controller.settings.watchWrist = $0.leadWrist }
            ), options: [(.right, "Right-handed", "Your left arm leads"), (.left, "Left-handed", "Your right arm leads")])
        }
    }

    private var watch: some View {
        @Bindable var controller = controller
        return VStack(alignment: .leading, spacing: 20) {
            art(.watch(controller.settings.watchWrist, controller.settings.watchCrown))
            SectionHeading("How do you wear your watch?", detail: "Tempo works on either wrist. Your lead wrist gives the best wrist readings.")
            ChoiceList(selection: $controller.settings.watchWrist, options: WristSide.allCases.reversed().map {
                ($0, $0 == .left ? "Left wrist" : "Right wrist", $0 == controller.settings.handedness.leadWrist ? "Your lead wrist" : "Your trail wrist")
            })
            SectionHeading("Which side is the Digital Crown on?", detail: "Look at the watch while you’re wearing it.")
            ChoiceList(selection: $controller.settings.watchCrown, options: [(.right, "Right side", "The usual setup"), (.left, "Left side", nil)])
        }
    }

    private var phone: some View {
        @Bindable var controller = controller
        return VStack(alignment: .leading, spacing: 20) {
            art(.phone(controller.settings.phonePlacement, controller.settings.handedness))
            SectionHeading("Where will your iPhone go?", detail: "It measures hip turn, so it needs to move with your pelvis. A snug fit works best.")
            ChoiceList(selection: $controller.settings.phonePlacement, options: PhonePlacement.allCases.map { ($0, $0.displayName, nil) })
            Text("You can leave the phone on your bag. You’ll still get tempo from your watch, but no hip readings.")
                .font(.subheadline).foregroundStyle(Palette.inkSecondary)
        }
    }

    private func art(_ subject: SetupArt.Subject) -> some View {
        SetupArt(subject: subject).frame(maxWidth: .infinity).frame(height: verticalSize == .compact ? 84 : 150).background(Palette.card, in: .rect(cornerRadius: 16))
    }

    private var headphones: some View {
        VStack(alignment: .leading, spacing: 20) {
            art(.headphones)
            SectionHeading("Wear your headphones, if you have them", detail: "AirPods or Beats with head tracking measure how much your head turns.")
            Card(spacing: 12) {
                Label("Wear both, snug enough not to move", systemImage: "airpodspro")
                Label("Hear your tempo after every swing", systemImage: "speaker.wave.2")
                Label("Head turn only. They can’t sense your head sliding", systemImage: "info.circle")
            }
            .foregroundStyle(Palette.ink)
        }
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 20) {
            SectionHeading("What Swingwright needs", detail: "You’ll be asked about each of these when it’s first needed.")
            Card(spacing: 18) {
                PermissionRow(symbol: "gyroscope", title: "Motion", text: "Reads movement from your iPhone and headphones to estimate hip turn and head rotation.")
                PermissionRow(symbol: "heart", title: "Health", text: "Keeps your watch and iPhone recording during practice, even when locked. Swings are only saved as workouts if you turn that on.")
                PermissionRow(symbol: "dot.radiowaves.left.and.right", title: "Bluetooth", text: "Only asked if you pair an optional arm sensor later.")
            }
            Text("You can say no to any of them. Swingwright works with the sensors you allow and tells you what’s missing.")
                .font(.subheadline).foregroundStyle(Palette.inkSecondary)
            if hasPrepared { DeviceList(showsDetails: false) }
        }
    }

    private var calibrate: some View {
        VStack(alignment: .leading, spacing: 20) {
            art(.address)
            SectionHeading("Calibrate, if you like", detail: "Holding still at address for a few seconds gives angles a starting point. You can also do it later from the sensors on Home.")
            ForEach([SensorSource.watch, .headphones, .phone]) { source in
                let usable = controller.devices[source]?.state.isUsable == true
                VStack(alignment: .leading, spacing: 6) {
                    Button { calibrating = source } label: {
                        HStack {
                            Label(source.displayName, systemImage: source.symbol)
                            Spacer()
                            if controller.calibrations[source] != nil {
                                StatusChip(text: "Calibrated", symbol: "checkmark", tone: .good)
                            } else {
                                Text(usable ? "Calibrate" : "Not connected").foregroundStyle(Palette.inkSecondary)
                            }
                        }
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(!usable)
                    if let step = source.nextStep(controller.devices[source]) {
                        Text(step).font(.subheadline).foregroundStyle(Palette.inkSecondary).padding(.horizontal, 4)
                    }
                }
            }
        }
    }
}

private struct PermissionRow: View {
    let symbol: String, title: String, text: String
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.title3).foregroundStyle(Palette.persimmon).frame(width: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).foregroundStyle(Palette.ink)
                Text(text).font(.subheadline).foregroundStyle(Palette.inkSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct ChoiceList<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(value: Value, title: String, detail: String?)]

    init(selection: Binding<Value>, options: [(Value, String, String?)]) {
        _selection = selection
        self.options = options.map { (value: $0.0, title: $0.1, detail: $0.2) }
    }

    var body: some View {
        VStack(spacing: 10) {
            ForEach(options, id: \.value) { option in
                let isSelected = option.value == selection
                Button { selection = option.value } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(option.title).font(.headline).foregroundStyle(Palette.ink)
                            if let detail = option.detail { Text(detail).font(.subheadline).foregroundStyle(Palette.inkSecondary) }
                        }
                        Spacer()
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle").font(.title3)
                            .foregroundStyle(isSelected ? Palette.persimmon : Palette.line)
                    }
                    .padding(16)
                    .background(Palette.card, in: .rect(cornerRadius: 12))
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(isSelected ? Palette.persimmon : .clear, lineWidth: 2) }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }
}

#if DEBUG
#Preview { PreviewHost { OnboardingView() } }
#endif
