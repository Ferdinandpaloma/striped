import SwiftUI
import SwingCore
import SwingSession

struct SessionSummaryView: View {
    let sessionID: UUID
    @Environment(PracticeController.self) private var controller
    @Environment(SessionLibrary.self) private var library
    @State private var pickedClub: Club?
    @State private var showsTable = LaunchOptions.has("-table")

    var body: some View {
        if let session = controller.record(sessionID, in: library) {
            content(session)
        } else {
            ContentUnavailableView("Session not found", systemImage: "tray", description: Text("It may have been deleted."))
                .background(Palette.canvas.ignoresSafeArea())
        }
    }

    private func content(_ session: SessionRecord) -> some View {
        let clubs = Club.allCases.filter { club in session.swings.contains { $0.club == club } }
        // The most used club comes up first.
        let club = pickedClub.flatMap { clubs.contains($0) ? $0 : nil }
            ?? clubs.max { a, b in session.swings.count { $0.club == a } < session.swings.count { $0.club == b } } ?? session.club
        let swings = session.swings.filter { $0.club == club }
        return Page {
            if session.isSimulated { SimulatedBanner() }
            Card(spacing: 6) {
                Text(session.startDate.formatted(.dateTime.weekday(.wide).month().day())).font(.figureLarge).foregroundStyle(Palette.ink)
                Text(session.startDate.formatted(date: .omitted, time: .shortened)).font(.aside).foregroundStyle(Palette.inkSecondary)
                Text(totals(session)).foregroundStyle(Palette.ink)
                Text(sensorLine(session)).font(.subheadline).foregroundStyle(Palette.inkSecondary)
            }
            .accessibilityElement(children: .combine)
            if session.swings.isEmpty {
                EmptyNote(title: "No swings were found", message: "Try raising swing sensitivity in Settings, and check that your watch was recording. Very short putts and chips are the hardest to spot.", symbol: "figure.golf")
            } else {
                insights(session)
                if controller.goalProgress != nil, !controller.isActive { GoalCard() }
                if clubs.count > 1 {
                    // Targets differ, so clubs are never averaged together.
                    ChipPicker("Club", selection: Binding(get: { club }, set: { pickedClub = $0 }),
                               options: clubs.map { club in (club, "\(club.displayName), \(session.swings.count { $0.club == club })") })
                }
                SessionChapters(swings: swings, club: club, sources: session.sources, settings: controller.settings)
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeading(clubs.count > 1 ? "\(club.displayName) swings" : "All swings")
                    Picker("Show", selection: $showsTable) { Text("Tempo").tag(false); Text("All measurements").tag(true) }
                        .pickerStyle(.segmented)
                    if showsTable { SwingTable(swings: swings) } else { SwingList(swings: swings) }
                }
                highlights(session)
            }
        }
        .navigationTitle("Session")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func totals(_ session: SessionRecord) -> String {
        let rehearsals = session.swings.count - session.countedSwings.count
        var text = Format.swings(session.countedSwings.count)
        if rehearsals > 0 { text += " and \(rehearsals) practice" }
        return text + (session.activeDuration > 0 ? " in \(Format.clock(session.activeDuration))" : ". The session was interrupted, so its length is unknown.")
    }

    private func sensorLine(_ session: SessionRecord) -> String {
        session.sources.isEmpty ? "No sensor details were saved" : "Recorded with " + session.sources.map(\.displayName).formatted()
    }

    @ViewBuilder private func insights(_ session: SessionRecord) -> some View {
        let ordered = session.insights.enumerated().sorted {
            (rank($0.element), $0.offset) < (rank($1.element), $1.offset)
        }.map(\.element)
        VStack(alignment: .leading, spacing: 12) {
            if let focus = ordered.first {
                SectionHeading(focus.severity == .attention ? "Work on this next" : "How it went")
                InsightCard(insight: focus, isFocus: true)
                if ordered.count > 1 {
                    DisclosureGroup("More from this session") {
                        VStack(spacing: 12) { ForEach(ordered.dropFirst()) { InsightCard(insight: $0, isFocus: false) } }.padding(.top, 8)
                    }
                    .font(.headline)
                }
            } else {
                EmptyNote(title: "No coaching notes this time", message: "Notes need several clean swings with the same club.", symbol: "text.bubble")
            }
        }
    }

    private func rank(_ insight: CoachingInsight) -> Int {
        switch insight.severity { case .attention: 0; case .info: 1; case .positive: 2 }
    }

    @ViewBuilder private func highlights(_ session: SessionRecord) -> some View {
        let swings = session.countedSwings
        let closest = swings.compactMap { s in s.value(.tempoRatio).map { (s, abs($0 - controller.settings.targets(for: s.club).tempoRatio)) } }.min { $0.1 < $1.1 }?.0
        let steadiest = swings.filter { $0.metric(.headStability) != nil }.max { $0.value(.headStability)! < $1.value(.headStability)! }
        let quickest = swings.filter { $0.metric(.peakWristAngularVelocity) != nil }.max { $0.value(.peakWristAngularVelocity)! < $1.value(.peakWristAngularVelocity)! }
        if closest != nil || steadiest != nil || quickest != nil {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeading("Highlights")
                Card {
                    if let closest { highlight("Closest to your target tempo", closest, .tempoRatio) }
                    if let steadiest { highlight("Steadiest head", steadiest, .headStability) }
                    if let quickest { highlight("Fastest wrist rotation", quickest, .peakWristAngularVelocity) }
                }
            }
        }
    }

    private func highlight(_ title: String, _ swing: SwingRecord, _ kind: MetricKind) -> some View {
        NavigationLink(value: swing.link) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(Palette.ink)
                    Text("Swing \(swing.index)").font(.subheadline).foregroundStyle(Palette.inkSecondary)
                }
                Spacer()
                Text(kind.formatted(swing.value(kind)!)).font(.figure).monospacedDigit().foregroundStyle(Palette.ink)
            }
            .frame(minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}

struct InsightCard: View {
    let insight: CoachingInsight
    let isFocus: Bool

    var body: some View {
        Card(spacing: 12) {
            Label(insight.title, systemImage: symbol).font(isFocus ? .screenHeading : .cardHeading).foregroundStyle(Palette.ink)
            Text(insight.explanation).font(.body).foregroundStyle(Palette.ink)
            Text(insight.evidence).font(.subheadline).foregroundStyle(Palette.inkSecondary)
            ConfidenceBadge(confidence: insight.confidence)
            if let drill = insight.drill {
                Text("Try this drill").font(.caption).foregroundStyle(Palette.inkSecondary)
                NavigationLink(value: DrillLink(drill: drill)) { DrillRow(drill: drill) }
                    .buttonStyle(.plain)
                    .background(Palette.inset, in: .rect(cornerRadius: 12))
            }
        }
    }

    private var symbol: String {
        switch insight.severity { case .positive: "checkmark.circle"; case .info: "info.circle"; case .attention: "scope" }
    }
}

#if DEBUG
private struct LatestSessionPreview: View {
    @Environment(SessionLibrary.self) private var library
    var body: some View {
        NavigationStack { if let id = library.sessions.first?.id { SessionSummaryView(sessionID: id).appDestinations() } }
    }
}
#Preview { PreviewHost { LatestSessionPreview() } }
#endif
