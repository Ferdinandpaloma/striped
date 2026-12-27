import SwiftUI
import SwingAudio
import SwingCore
import SwingSensors
import SwingSession

struct PracticeView: View {
    @Environment(PracticeController.self) private var controller
    @Environment(Router.self) private var router
    @Environment(SessionLibrary.self) private var library
    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.practicePath) {
            Group {
                if controller.isActive { LivePracticeView() } else { PracticeSetupView() }
            }
            .navigationTitle("Practice")
            .navigationBarTitleDisplayMode(controller.isActive ? .inline : .large)
            .appDestinations()
            #if DEBUG
            .onAppear(perform: openRequestedScreen)
            #endif
        }
    }

    #if DEBUG
    @State private var hasOpened = false
    private func openRequestedScreen() {
        guard !hasOpened else { return }
        hasOpened = true
        if LaunchOptions.has("-openGoal") { router.practicePath.append(GoalLink()) }
        if LaunchOptions.has("-openDrills") { router.practicePath.append(DrillLibraryLink()) }
        if LaunchOptions.has("-openDrill"), let drill = controller.drills.first { router.practicePath.append(DrillLink(drill: drill)) }
        if LaunchOptions.has("-openMeasurement") { router.practicePath.append(MeasurementLink(kind: .tempoRatio, scope: .club(.iron))) }
        if LaunchOptions.has("-openCamera") { router.practicePath.append(CameraLink()) }
        if LaunchOptions.has("-openCalibration") { router.practicePath.append(DeviceLink(source: .phone)) }
        if LaunchOptions.has("-openDevices") { router.practicePath.append(DevicesLink()) }
        guard let session = library.sessions.first(where: { !$0.swings.isEmpty }) else { return }
        if LaunchOptions.has("-openLatestSession") { router.practicePath.append(SessionLink(id: session.id)) }
        if LaunchOptions.has("-openLatestSwing"), let swing = session.swings.last { router.practicePath.append(swing.link) }
        if LaunchOptions.has("-openCompare"), session.swings.count > 1 {
            router.practicePath.append(CompareLink(first: session.swings[session.swings.count - 1].link, second: session.swings[0].link))
        }
    }
    #endif
}

struct PracticeSetupView: View {
    @Environment(PracticeController.self) private var controller
    @Environment(SessionLibrary.self) private var library
    @Environment(Router.self) private var router

    var body: some View {
        @Bindable var router = router
        let target = controller.settings.targets(for: router.club)
        Page {
            if controller.settings.useSimulatedSensors { SimulatedBanner() }
            VStack(alignment: .leading, spacing: 12) {
                SectionHeading("Club")
                ChipPicker("Club", selection: $router.club, options: Club.allCases.map { ($0, $0.displayName) })
                Text("Target tempo \(Format.ratio(target.tempoRatio)), give or take \(String(format: "%.1f", target.tempoTolerance))")
                    .font(.subheadline).foregroundStyle(Palette.inkSecondary)
            }
            WristSensorNotice(club: router.club)
            ActiveDrillCard()
            Button("Start practice") { Task { await controller.start(club: router.club) } }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(controller.state != .idle)
            VStack(alignment: .leading, spacing: 12) {
                SectionHeading("Sensors", detail: "Any one is enough to start. More sensors measure more.")
                ReadinessCard()
                if !controller.settings.useSimulatedSensors, controller.devices.values.allSatisfy({ !$0.state.isUsable }) {
                    Button("Explore with simulated sensors") { controller.setSimulated(true) }.buttonStyle(SecondaryButtonStyle())
                }
            }
            GoalCard()
            if let latest = library.included(controller.settings).first(where: { $0.endDate != nil && !$0.swings.isEmpty }) { LastTimeSection(session: latest) }
            MetronomeCard()
            NavigationLink(value: CameraLink()) {
                Card {
                    Label("Camera mode", systemImage: "video").font(.cardHeading).foregroundStyle(Palette.ink)
                    Text("Films your swing and estimates your body position in 2D. It needs your iPhone on a tripod, so it works separately from sensor sessions.")
                        .font(.subheadline).foregroundStyle(Palette.inkSecondary)
                    Text("Open camera mode").font(.headline).foregroundStyle(Palette.accent)
                }
                .multilineTextAlignment(.leading)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            DrillsLink()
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

struct LivePracticeView: View {
    @Environment(PracticeController.self) private var controller
    @Environment(Router.self) private var router
    @State private var confirmsStop = false
    @State private var isPocketed = false
    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Landscape is too short to stack the figures and the buttons.
    private var isSideBySide: Bool { verticalSize == .compact && !typeSize.isAccessibilitySize }

    var body: some View {
        let layout = isSideBySide ? AnyLayout(HStackLayout(alignment: .top, spacing: 12)) : AnyLayout(VStackLayout(spacing: 20))
        Page(spacing: 20) {
            if controller.session?.isSimulated == true { SimulatedBanner() }
            layout {
                LiveHero()
                controls.frame(maxWidth: isSideBySide ? 230 : .infinity)
            }
            GoalCard()
            ActiveDrillCard()
            LatestPath(swing: controller.latestSwing)
            LatestStart(swing: controller.latestSwing)
            if let club = controller.session?.club { WristSensorNotice(club: club) }
            SensorStrip()
            LiveMetrics(swing: controller.latestSwing, stroke: (controller.session?.club ?? router.club).stroke)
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
            if isSideBySide { extras } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { extras }
                    VStack(spacing: 10) { extras }
                }
            }
            if missed > 0 {
                Text("\(missed == 1 ? "1 missed swing" : "\(missed) missed swings") noted at that point in your recording.")
                    .font(.subheadline).foregroundStyle(Palette.inkSecondary)
            }
        }
    }

    private var missed: Int { controller.session?.events?.count { $0.kind == .flaggedMissed } ?? 0 }

    @ViewBuilder private var extras: some View {
        Button("Missed a swing") {
            Task {
                await controller.flagMissedSwing()
                UIAccessibility.post(notification: .announcement, argument: "Missed swing noted")
            }
        }
        .buttonStyle(SecondaryButtonStyle())
        .disabled(controller.state != .recording && controller.state != .paused)
        .sensoryFeedback(.success, trigger: missed)
        .accessibilityHint("Marks a swing that was not counted")
        Button("Pocket lock") { isPocketed = true }
            .buttonStyle(SecondaryButtonStyle())
            .accessibilityHint("Ignores touches while your iPhone is in a pocket")
    }
}

/// Shape of the latest swing, and how even it was for short strokes.
private struct LatestPath: View {
    let swing: SwingRecord?
    @Environment(PracticeController.self) private var controller

    var body: some View {
        if let swing, let path = swing.path {
            Card(spacing: 12) {
                Text("Latest hand path").font(.cardHeading).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
                HandTraceView(trace: HandTrace(path, handedness: controller.settings.handedness)).frame(height: 150)
                    .frame(maxWidth: .infinity).background(Palette.inset, in: .rect(cornerRadius: 10))
                Text("Estimated shape from the front.").font(.caption).foregroundStyle(Palette.inkSecondary)
                if swing.club.stroke != .full, let balance = swing.metric(.strokeBalance) { StrokeBalanceView(balance: balance) }
            }
        }
    }
}

/// Marks the latest shot while it is fresh, for the club face estimate.
private struct LatestStart: View {
    let swing: SwingRecord?

    var body: some View {
        if let swing, swing.club.stroke == .full, swing.metric(.wristRotationAtImpact) != nil {
            Card(spacing: 10) {
                Text("Where did swing \(swing.index) start?").font(.cardHeading).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
                StartLinePicker(swing: swing)
                Text("Optional. Marked shots teach the club face estimate.").font(.caption).foregroundStyle(Palette.inkSecondary)
            }
        }
    }
}

/// The part of the screen meant to be read from address: last tempo, swing count, time and phase.
private struct LiveHero: View {
    @Environment(PracticeController.self) private var controller
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSize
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
                .font(.display(min(tempoSize, verticalSize == .compact ? 90 : 170))).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.4)
                .foregroundStyle(Palette.onSlate)
                .contentTransition(.numericText())
                .animation(reduceMotion ? nil : .snappy, value: tempo)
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
            if let label = controller.nextLabel {
                Label("Next: \(label)", systemImage: "waveform").font(.headline).foregroundStyle(Palette.onSlate)
            }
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
    let stroke: StrokeType

    private var kinds: [MetricKind] {
        [.backswingDuration, .downswingDuration] + (stroke == .full ? [.hipTurnBackswing, .headYawRange] : [.strokeBalance, .headPeakRotationAtImpact])
    }

    var body: some View {
        TileGrid {
            ForEach(kinds) { kind in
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
                Text("\(controller.swings.count)").font(.display(96)).monospacedDigit()
                Text(controller.swings.count == 1 ? "swing" : "swings").font(.title3)
                if controller.state == .paused { Label("Paused", systemImage: "pause.fill") }
                if let error = controller.errorMessage { Text(error).font(.subheadline).multilineTextAlignment(.center) }
                Spacer()
                Label(isHolding ? "Keep holding" : "Hold to unlock", systemImage: "lock.open")
                    .font(.headline).padding(.horizontal, 24).frame(minHeight: 60)
                    .background(.white.opacity(isHolding ? 0.3 : 0.12), in: .rect(cornerRadius: 24))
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

#if DEBUG
#Preview { PreviewHost { PracticeView() } }
#endif
