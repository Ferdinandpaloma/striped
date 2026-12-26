import SwiftUI
import SwingCore
import SwingSession

struct HomeView: View {
    @Environment(PracticeController.self) private var controller
    @Environment(SessionLibrary.self) private var library
    @Environment(Router.self) private var router
    @State private var path = NavigationPath()

    private var sessions: [SessionRecord] { library.included(controller.settings) }

    var body: some View {
        NavigationStack(path: $path) {
            Page {
                if controller.settings.useSimulatedSensors { SimulatedBanner() }
                startCard
                GoalCard()
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeading("Sensors")
                    ReadinessCard()
                }
                if let error = library.loadError {
                    EmptyNote(title: "Sessions could not be loaded", message: error, symbol: "exclamationmark.triangle")
                } else if let latest = sessions.first(where: { $0.endDate != nil && !$0.swings.isEmpty }) {
                    latestSession(latest)
                    summary
                } else if library.isLoaded {
                    EmptyNote(title: "No swings yet", message: "After your first session, your tempo, consistency and progress show up here.", symbol: "figure.golf")
                    if !controller.settings.useSimulatedSensors, controller.devices.values.allSatisfy({ !$0.state.isUsable }) {
                        Button("Explore with simulated sensors") { controller.setSimulated(true) }.buttonStyle(SecondaryButtonStyle())
                    }
                }
                drillsLink
            }
            .navigationTitle("Swingwright")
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
        if LaunchOptions.has("-openGoal") { path.append(GoalLink()) }
        if LaunchOptions.has("-openDrills") { path.append(DrillLibraryLink()) }
        if LaunchOptions.has("-openDrill"), let drill = controller.drills.first { path.append(DrillLink(drill: drill)) }
        if LaunchOptions.has("-openMeasurement") { path.append(MeasurementLink(kind: .tempoRatio, scope: .club(.iron))) }
        if LaunchOptions.has("-openCamera") { path.append(CameraLink()) }
        if LaunchOptions.has("-openCalibration") { path.append(DeviceLink(source: .phone)) }
        if LaunchOptions.has("-openDevices") { path.append(DevicesLink()) }
        guard let session = library.sessions.first(where: { !$0.swings.isEmpty }) else { return }
        if LaunchOptions.has("-openLatestSession") { path.append(SessionLink(id: session.id)) }
        if LaunchOptions.has("-openLatestSwing"), let swing = session.swings.last { path.append(swing.link) }
        if LaunchOptions.has("-openCompare"), session.swings.count > 1 {
            path.append(CompareLink(first: session.swings[session.swings.count - 1].link, second: session.swings[0].link))
        }
    }
    #endif

    private var startCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(controller.isActive ? "Session in progress" : "Ready to practice?").font(.screenHeading).foregroundStyle(Palette.onSlate)
                let target = controller.settings.targets(for: router.club)
                Text("\(router.club.displayName), target tempo \(Format.ratio(target.tempoRatio))").foregroundStyle(Palette.onSlateSecondary)
            }
            .accessibilityElement(children: .combine)
            TempoBar(backswing: controller.settings.targets(for: router.club).tempoRatio, downswing: 1, height: 12,
                     backswingColor: Palette.slateBackswing, downswingColor: Palette.slateDownswing)
            Button {
                router.tab = .practice
                if !controller.isActive { Task { await controller.start(club: router.club) } }
            } label: { Text(controller.isActive ? "Return to session" : "Start practice") }
                .buttonStyle(PrimaryButtonStyle())
        }
        .padding(18)
        .background(Palette.slate, in: .rect(cornerRadius: 16))
    }

    /// The session, the one thing to work on, and its drill.
    private func latestSession(_ session: SessionRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading("Latest session")
            Card(spacing: 14) {
                NavigationLink(value: SessionLink(id: session.id)) {
                    HStack {
                        SessionRow(session: session, showsSimulated: false)
                        Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.inkSecondary).accessibilityHidden(true)
                    }
                }
                .buttonStyle(.plain)
                if let focus = session.insights.first(where: { $0.severity == .attention }) ?? session.insights.first {
                    Divider().overlay(Palette.line)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(focus.severity == .attention ? "Work on this next" : "How it went").font(.subheadline).foregroundStyle(Palette.inkSecondary)
                        Text(focus.title).font(.headline).foregroundStyle(Palette.ink)
                    }
                    .accessibilityElement(children: .combine)
                    if let drill = focus.drill {
                        NavigationLink(value: DrillLink(drill: drill)) { DrillRow(drill: drill) }
                            .buttonStyle(.plain).background(Palette.inset, in: .rect(cornerRadius: 12))
                    }
                }
            }
        }
    }

    private var summary: some View {
        let recent = sessions.filter { $0.startDate > Date().addingTimeInterval(-30 * 86_400) }
        let swings = recent.flatMap(\.countedSwings)
        // Tempo targets differ per club, so the headline and chart follow the selected club.
        let clubTempo = swings.filter { $0.club == router.club }.statistics(.tempoRatio)
        let points = TrendPoint.points(.tempoRatio, sessions: sessions, club: router.club)
        let target = controller.settings.targets(for: router.club)
        return VStack(alignment: .leading, spacing: 12) {
            SectionHeading("Last 30 days")
            TileGrid {
                StatTile(label: "Sessions", value: "\(recent.count)")
                StatTile(label: "Swings", value: "\(swings.count)")
                StatTile(label: "Average tempo", value: clubTempo.map { Format.ratio($0.mean) }, note: router.club.displayName)
                StatTile(label: "Tempo consistency", value: clubTempo?.consistency.map(Format.percent),
                         note: clubTempo?.consistency == nil ? "Needs 3 swings with this club" : router.club.displayName)
            }
            if points.count >= 2 {
                Card {
                    Text("Tempo with \(router.club.displayName.lowercased())").font(.cardHeading)
                    TrendChart(kind: .tempoRatio, points: points,
                               target: MetricTarget.tempo.range(target))
                }
            }
        }
    }

    private var drillsLink: some View {
        NavigationLink(value: DrillLibraryLink()) {
            Card {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Drills").font(.cardHeading).foregroundStyle(Palette.ink)
                        Text("Browse by stroke and by what they train.").font(.subheadline).foregroundStyle(Palette.inkSecondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.inkSecondary).accessibilityHidden(true)
                }
            }
            .multilineTextAlignment(.leading)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}

#if DEBUG
#Preview { PreviewHost { HomeView() } }
#Preview("Dark, large text") { PreviewHost { HomeView() }.preferredColorScheme(.dark).dynamicTypeSize(.accessibility2) }
#endif
