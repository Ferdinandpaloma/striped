import SwiftUI
import SwingAudio
import SwingCore
import SwingSensors
import SwingSession

struct PracticeView: View {
    @Environment(PracticeController.self) private var controller
    var body: some View {
        NavigationStack {
            Group {
                if controller.isActive { LivePracticeView() } else { PracticeSetupView() }
            }
            .navigationTitle("Practice")
            .navigationBarTitleDisplayMode(controller.isActive ? .inline : .large)
            .appDestinations()
        }
    }
}

struct PracticeSetupView: View {
    @Environment(PracticeController.self) private var controller
    @Environment(Router.self) private var router

    var body: some View {
        @Bindable var router = router
        let target = controller.settings.targets(for: router.club)
        Page {
            if controller.settings.useSimulatedSensors { SimulatedBanner() }
            VStack(alignment: .leading, spacing: 12) {
                SectionHeading("Club")
                ClubPicker(selection: $router.club)
                Text("Target tempo \(Format.ratio(target.tempoRatio)), give or take \(String(format: "%.1f", target.tempoTolerance))")
                    .font(.subheadline).foregroundStyle(Palette.inkSecondary)
            }
            WristSensorNotice(club: router.club)
            Button("Start practice") { Task { await controller.start(club: router.club) } }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(controller.state != .idle)
            VStack(alignment: .leading, spacing: 12) {
                SectionHeading("Sensors", detail: "You can start with any one of these. More sensors give you more readings.")
                DeviceList()
            }
            MetronomeCard()
            NavigationLink(value: CameraLink()) {
                Card {
                    Label("Camera mode", systemImage: "video").font(.cardHeading).foregroundStyle(Palette.ink)
                    Text("Films your swing and estimates your body position in 2D. It needs your iPhone on a tripod, so it works separately from sensor sessions.")
                        .font(.subheadline).foregroundStyle(Palette.inkSecondary)
                    Text("Open camera mode").font(.headline).foregroundStyle(Palette.persimmon)
                }
                .multilineTextAlignment(.leading)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
        }
    }
}

/// Chips and putts cannot be detected from the phone alone.
struct WristSensorNotice: View {
    let club: Club
    @Environment(PracticeController.self) private var controller

    var body: some View {
        let wrist = [SensorSource.watch, .externalLeadArm, .externalTrailArm]
        if club.stroke.needsWristSensor, !wrist.contains(where: { controller.devices[$0]?.state.isUsable == true }) {
            Label("\(club.displayName) needs an Apple Watch or arm sensor. Your hips move too little for your iPhone to detect these swings.",
                  systemImage: "applewatch.slash")
                .font(.subheadline).foregroundStyle(Palette.inkSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct ClubPicker: View {
    @Binding var selection: Club
    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(Club.allCases) { club in
                    let isSelected = club == selection
                    Button(club.displayName) { selection = club }
                        .font(.headline)
                        .foregroundStyle(isSelected ? Palette.card : Palette.ink)
                        .padding(.horizontal, 16).frame(minHeight: 46)
                        .background(isSelected ? Palette.ink : Palette.card, in: .rect(cornerRadius: 10))
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .accessibilityLabel("Club")
    }
}

struct LivePracticeView: View {
    @Environment(PracticeController.self) private var controller
    @Environment(Router.self) private var router
    @State private var confirmsStop = false
    @State private var isPocketed = false

    var body: some View {
        Page(spacing: 20) {
            if controller.session?.isSimulated == true { SimulatedBanner() }
            LiveHero()
            controls
            if let club = controller.session?.club { WristSensorNotice(club: club) }
            SensorStrip()
            LiveMetrics(swing: controller.latestSwing)
            if !controller.swings.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeading("Recent swings")
                    SwingList(swings: Array(controller.swings.suffix(6).reversed()))
                }
            }
            MetronomeCard()
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Club", selection: Binding(get: { controller.session?.club ?? router.club }, set: { club in
                        router.club = club
                        Task { await controller.changeClub(club) }
                    })) { ForEach(Club.allCases) { Text($0.displayName).tag($0) } }
                } label: { Text(controller.session?.club.displayName ?? "Club") }
                    .accessibilityLabel("Club, \(controller.session?.club.displayName ?? "")")
            }
        }
        .fullScreenCover(isPresented: $isPocketed) { PocketModeView().handlesErrorsInline() }
        .onChange(of: controller.isActive) { _, active in if !active { isPocketed = false } }
        .confirmationDialog("End this session?", isPresented: $confirmsStop, titleVisibility: .visible) {
            Button("End and see summary") { Task { await controller.stop() } }
            Button("Keep practicing", role: .cancel) {}
        }
    }

    private var controls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                if controller.state == .paused {
                    Button("Resume") { Task { await controller.resume() } }.buttonStyle(PrimaryButtonStyle())
                } else {
                    Button("Pause") { Task { await controller.pause() } }.buttonStyle(SecondaryButtonStyle())
                }
                Button("End") { confirmsStop = true }.buttonStyle(SecondaryButtonStyle())
            }
            .disabled(controller.state != .recording && controller.state != .paused)
            Button("Lock screen for my pocket", systemImage: "lock") { isPocketed = true }.font(.headline).frame(minHeight: 44)
        }
    }
}

/// The part of the screen meant to be read from address: last tempo, swing count, time and phase.
private struct LiveHero: View {
    @Environment(PracticeController.self) private var controller
    @ScaledMetric(relativeTo: .largeTitle) private var tempoSize = 120.0

    var body: some View {
        let swing = controller.latestSwing
        let tempo = swing?.value(.tempoRatio)
        let target = controller.settings.targets(for: swing?.club ?? controller.session?.club ?? .iron)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                phase
                Spacer()
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(Format.clock(controller.elapsed(at: context.date))).monospacedDigit()
                        .accessibilityLabel("Elapsed time \(Format.clock(controller.elapsed(at: context.date)))")
                }
            }
            .font(.headline).foregroundStyle(Palette.onSlateSecondary)

            Text(tempo.map(Format.ratio) ?? (swing == nil ? "Ready" : "No tempo"))
                .font(.system(size: min(tempoSize, 170), weight: .bold).width(.condensed)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.4)
                .foregroundStyle(Palette.onSlate)
                .contentTransition(.numericText())
                .animation(.snappy, value: tempo)
                .accessibilityLabel(tempo.map { "Last tempo \(Format.spokenRatio($0))" } ?? "No tempo yet")
            if let swing {
                TempoBar(backswing: swing.timeline.backswingDuration, downswing: swing.timeline.downswingDuration, height: 14,
                         backswingColor: Palette.slateBackswing, downswingColor: Palette.slateDownswing)
            }
            ViewThatFits(in: .horizontal) {
                HStack { verdict(tempo, target); Spacer(); count }
                VStack(alignment: .leading, spacing: 6) { verdict(tempo, target); count }
            }
            .font(.title3.weight(.semibold))
            .padding(.top, 2)
        }
        .padding(18)
        .background(Palette.slate, in: .rect(cornerRadius: 16))
    }

    private var count: some View {
        Text(Format.swings(controller.swings.count)).monospacedDigit().foregroundStyle(Palette.onSlate)
            .contentTransition(.numericText())
    }

    @ViewBuilder private var phase: some View {
        switch controller.state {
        case .starting: Label("Starting sensors", systemImage: "hourglass")
        case .stopping: Label("Finishing up", systemImage: "hourglass")
        case .paused: Label("Paused", systemImage: "pause.fill").foregroundStyle(Palette.slateCaution)
        default:
            if let phase = controller.currentPhase {
                Label(phase.displayName, systemImage: "figure.golf").foregroundStyle(Palette.slateDownswing)
            } else {
                Label("Waiting for a swing", systemImage: "record.circle")
            }
        }
    }

    @ViewBuilder private func verdict(_ tempo: Double?, _ target: SwingTargets) -> some View {
        if let tempo {
            if target.contains(tempo: tempo) {
                Label("On target", systemImage: "checkmark").foregroundStyle(Palette.slateGood)
            } else if tempo > target.tempoRatio {
                Label("Above your \(Format.ratio(target.tempoRatio)) target", systemImage: "arrow.up").foregroundStyle(Palette.slateCaution)
            } else {
                Label("Below your \(Format.ratio(target.tempoRatio)) target", systemImage: "arrow.down").foregroundStyle(Palette.slateCaution)
            }
        } else {
            Text("Your target is \(Format.ratio(target.tempoRatio))").foregroundStyle(Palette.onSlateSecondary)
        }
    }
}

private struct SensorStrip: View {
    @Environment(PracticeController.self) private var controller
    /// Arm sensors appear only when paired.
    private var sources: [SensorSource] {
        SensorSource.allCases.filter { source in
            guard controller.devices[source] != nil else { return false }
            return [.watch, .headphones, .phone].contains(source) || BluetoothIMUManager.shared.remembered[source] != nil
        }
    }
    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(sources) { source in
                    let status = controller.devices[source]
                    let state = status?.state ?? .disconnected
                    HStack(spacing: 8) {
                        Image(systemName: source.symbol)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(source.displayName).font(.subheadline.weight(.medium)).foregroundStyle(Palette.ink)
                            Text(detail(status)).font(.caption).monospacedDigit().foregroundStyle(state.tone.color)
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Palette.card, in: .rect(cornerRadius: 10))
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }

    private func detail(_ status: DeviceStatus?) -> String {
        guard let status else { return "Not found" }
        if status.state == .streaming, let rate = status.sampleRate { return String(format: "Recording, %.0f Hz", rate) }
        return status.state.displayName
    }
}

/// Key numbers from the latest swing. Missing sensors are named instead of shown as zero.
private struct LiveMetrics: View {
    let swing: SwingRecord?
    private static let kinds: [MetricKind] = [.backswingDuration, .downswingDuration, .hipTurnBackswing, .headYawRange]

    var body: some View {
        TileGrid {
            ForEach(Self.kinds) { kind in
                let metric = swing?.metric(kind)
                StatTile(label: kind.displayName, value: metric.map { kind.formatted($0.value) },
                         missing: swing == nil ? "–" : "No data", note: note(kind, metric))
            }
        }
    }

    private func note(_ kind: MetricKind, _ metric: Metric?) -> String {
        if let metric { return metric.provenance.displayName }
        guard swing != nil else { return "Waiting for a swing" }
        return switch kind.group {
        case .hip: "No usable iPhone motion"
        case .head: "No usable headphone motion"
        default: "No usable watch motion"
        }
    }
}

/// Black screen that ignores stray touches while the phone rides in a pocket.
struct PocketModeView: View {
    @Environment(PracticeController.self) private var controller
    @Environment(\.dismiss) private var dismiss
    @GestureState private var isHolding = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 14) {
                Spacer()
                Text("\(controller.swings.count)").font(.system(size: 96, weight: .bold).width(.condensed)).monospacedDigit()
                Text(controller.swings.count == 1 ? "swing" : "swings").font(.title3)
                if controller.state == .paused { Label("Paused", systemImage: "pause.fill") }
                if let error = controller.errorMessage { Text(error).font(.subheadline).multilineTextAlignment(.center) }
                Spacer()
                Label(isHolding ? "Keep holding" : "Hold to unlock", systemImage: "lock.open")
                    .font(.headline).padding(.horizontal, 24).frame(minHeight: 60)
                    .background(.white.opacity(isHolding ? 0.3 : 0.12), in: .rect(cornerRadius: 14))
                    .gesture(LongPressGesture(minimumDuration: 1.2).updating($isHolding) { value, state, _ in state = value }
                        .onEnded { _ in dismiss() })
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { dismiss() }
            }
            .foregroundStyle(.white.opacity(0.75))
            .padding(32)
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        // Turns the display off entirely while the sensor is covered, on iPhones that support it.
        .onAppear { UIDevice.current.isProximityMonitoringEnabled = true }
        .onDisappear { UIDevice.current.isProximityMonitoringEnabled = false }
    }
}

struct MetronomeCard: View {
    @Environment(PracticeController.self) private var controller
    @Environment(Metronome.self) private var metronome
    @State private var isExpanded = false

    var body: some View {
        @Bindable var controller = controller
        let settings = controller.settings.metronome
        Card {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tempo metronome").font(.cardHeading).accessibilityAddTraits(.isHeader)
                    Text("\(Format.ratio(settings.ratio)) in \(Format.seconds(settings.swingDuration))")
                        .font(.subheadline).monospacedDigit().foregroundStyle(Palette.inkSecondary)
                }
                Spacer()
                Button { toggle() } label: {
                    Image(systemName: metronome.isRunning ? "stop.fill" : "play.fill").font(.title3)
                        .foregroundStyle(Palette.onPersimmon).frame(width: 52, height: 52)
                        .background(Palette.persimmon, in: .circle)
                }
                .accessibilityLabel(metronome.isRunning ? "Stop metronome" : "Start metronome")
            }
            HStack(spacing: 8) {
                beat("Takeaway", .takeaway); beat("Top", .top); beat("Impact", .impact)
            }
            .accessibilityHidden(true)
            DisclosureGroup("Adjust", isExpanded: $isExpanded) { MetronomeControls(settings: $controller.settings.metronome).padding(.top, 8) }
                .font(.headline)
        }
        .onChange(of: settings) { _, new in
            if metronome.isRunning { metronome.start(new, volume: controller.settings.audio.volume) }
        }
    }

    private func toggle() {
        if metronome.isRunning { metronome.stop() } else {
            metronome.start(controller.settings.metronome, volume: controller.settings.audio.volume)
        }
    }

    private func beat(_ name: String, _ beat: Metronome.Beat) -> some View {
        let isOn = metronome.isRunning && metronome.lastBeat == beat
        return Text(name).font(.caption).lineLimit(1).minimumScaleFactor(0.7)
            .foregroundStyle(isOn ? Palette.card : Palette.inkSecondary)
            .frame(maxWidth: .infinity).padding(.vertical, 6)
            .background(isOn ? Palette.ink : Palette.inset, in: .rect(cornerRadius: 6))
    }
}

struct MetronomeControls: View {
    @Binding var settings: MetronomeSettings
    var body: some View {
        VStack(spacing: 14) {
            ValueSlider(title: "Ratio", value: $settings.ratio, range: 1.5...4, step: 0.1, text: Format.ratio(settings.ratio))
            ValueSlider(title: "Takeaway to impact", value: $settings.swingDuration, range: 0.6...2, step: 0.05, text: Format.seconds(settings.swingDuration))
            ValueSlider(title: "Rest between swings", value: $settings.restDuration, range: 0.5...8, step: 0.5, text: String(format: "%.1f s", settings.restDuration))
        }
        .font(.body)
    }
}

struct ValueSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack { Text(title); Spacer(); Text(text).monospacedDigit().foregroundStyle(Palette.inkSecondary) }
                .accessibilityHidden(true)
            Slider(value: $value, in: range, step: step).accessibilityLabel(title).accessibilityValue(text)
        }
    }
}

#if DEBUG
#Preview { PreviewHost { PracticeView() } }
#endif
