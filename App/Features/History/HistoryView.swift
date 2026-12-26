import SwiftUI
import SwingCore
import SwingSession

struct HistoryView: View {
    enum Mode: String, CaseIterable { case sessions = "Sessions", progress = "Progress" }
    enum Period: String, CaseIterable, Identifiable {
        case week = "Last 7 days", month = "Last 30 days", quarter = "Last 90 days", all = "All time"
        var id: Self { self }
        var days: Double? {
            switch self { case .week: 7; case .month: 30; case .quarter: 90; case .all: nil }
        }
    }

    @Environment(PracticeController.self) private var controller
    @Environment(SessionLibrary.self) private var library
    @State private var mode = LaunchOptions.has("-progress") ? Mode.progress : .sessions
    @State private var period = Period.all
    @State private var club: Club?
    @State private var pendingDeletion: SessionRecord?

    private func filtered(_ sessions: [SessionRecord]) -> [SessionRecord] {
        let start = period.days.map { Date().addingTimeInterval(-$0 * 86_400) } ?? .distantPast
        return sessions.filter { s in s.startDate >= start && (club == nil || s.club == club || s.swings.contains { $0.club == club }) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("View", selection: $mode) { ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented)
                        .listRowInsets(EdgeInsets())
                }
                .listRowBackground(Color.clear)
                Section {
                    Picker("Dates", selection: $period) { ForEach(Period.allCases) { Text($0.rawValue).tag($0) } }
                    Picker("Club", selection: $club) {
                        Text("All clubs").tag(Club?.none)
                        ForEach(Club.allCases) { Text($0.displayName).tag(Club?.some($0)) }
                    }
                }
                .listRowBackground(Palette.card)
                if let error = library.loadError {
                    Section { Label(error, systemImage: "exclamationmark.triangle") }
                } else if mode == .sessions { sessionList } else {
                    ProgressSections(sessions: filtered(library.included(controller.settings)), club: club)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.canvas.ignoresSafeArea())
            .navigationTitle("History")
            .appDestinations()
            .confirmationDialog("Delete this session?", isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
                                titleVisibility: .visible, presenting: pendingDeletion) { session in
                Button("Delete session", role: .destructive) { Task { await controller.deleteSession(id: session.id) } }
            } message: { session in Text("\(Format.swings(session.swings.count)) and the raw recording will be deleted. You can’t undo this.") }
        }
    }

    @ViewBuilder private var sessionList: some View {
        let sessions = filtered(library.sessions)
        if sessions.isEmpty {
            Section {
                ContentUnavailableView {
                    Label(library.sessions.isEmpty ? "No sessions yet" : "Nothing matches", systemImage: "list.bullet.rectangle")
                } description: {
                    Text(library.sessions.isEmpty ? "Your practice sessions are saved here when you end them." : "Try a longer date range or another club.")
                }
            }
            .listRowBackground(Color.clear)
        }
        let months = Dictionary(grouping: sessions) { Calendar.current.dateInterval(of: .month, for: $0.startDate)?.start ?? $0.startDate }
        ForEach(months.keys.sorted(by: >), id: \.self) { month in
            Section {
                ForEach(months[month] ?? []) { session in
                    let isLive = controller.isActive && controller.session?.id == session.id
                    NavigationLink(value: SessionLink(id: session.id)) { SessionRow(session: session) }
                        .swipeActions {
                            if !isLive { Button("Delete") { pendingDeletion = session }.tint(Palette.bad) }
                        }
                        .accessibilityAction(named: "Delete session") { if !isLive { pendingDeletion = session } }
                }
            } header: { ListHeading(month.formatted(.dateTime.month(.wide).year())) }
                .listRowBackground(Palette.card)
        }
    }
}

private struct ProgressSections: View {
    let sessions: [SessionRecord]
    let club: Club?
    @Environment(PracticeController.self) private var controller
    @State private var kind = MetricKind.tempoRatio

    private var swings: [SwingRecord] { sessions.flatMap { $0.swings(with: club) } }

    var body: some View {
        if swings.isEmpty {
            Section {
                ContentUnavailableView("No progress to show yet", systemImage: "chart.xyaxis.line",
                                       description: Text("Trends and personal bests appear once you have recorded swings. Simulated sessions are left out unless simulated sensors are on."))
            }
            .listRowBackground(Color.clear)
        } else {
            Section {
                if controller.settings.useSimulatedSensors { SimulatedBanner(text: "Simulated sessions are included because simulated sensors are on.") }
                let present = Set(swings.flatMap { $0.metrics.map(\.kind) })
                Picker("Measurement", selection: $kind) {
                    ForEach(MetricKind.allCases.filter { present.contains($0) || $0 == kind }) { Text($0.displayName).tag($0) }
                }
                let points = TrendPoint.points(kind, sessions: sessions, club: club)
                if points.count >= 2 {
                    TrendChart(kind: kind, points: points, targetRange: targetRange).padding(.vertical, 6)
                } else {
                    Text(points.isEmpty ? "None of these sessions measured this." : "One more session with this measurement will start a trend.")
                        .foregroundStyle(Palette.inkSecondary)
                }
            } header: { ListHeading("Trend") } footer: {
                if club == nil { Text("Each point is a session average across all clubs. Pick one club for a fairer comparison.") }
                else { Text("Each point is a session average.") }
            }
            .listRowBackground(Palette.card)
            Section {
                ForEach(bests) { best in
                    NavigationLink(value: best.session) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(best.title).font(.subheadline).foregroundStyle(Palette.inkSecondary)
                            Text(best.value).font(.figure).monospacedDigit().foregroundStyle(Palette.ink)
                            Text(best.detail).font(.caption).foregroundStyle(Palette.inkSecondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            } header: { ListHeading("Personal bests") }
                .listRowBackground(Palette.card)
        }
    }

    private var targetRange: ClosedRange<Double>? {
        guard kind == .tempoRatio, let club else { return nil }
        let target = controller.settings.targets(for: club)
        return (target.tempoRatio - target.tempoTolerance)...(target.tempoRatio + target.tempoTolerance)
    }

    private struct Best: Identifiable { let title: String, value: String, detail: String, session: SessionLink; var id: String { title } }

    private var bests: [Best] {
        var result: [Best] = []
        func day(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .omitted) }

        let consistent = sessions.flatMap { session in
            Club.allCases.filter { club == nil || $0 == club }.compactMap { c -> (Double, SessionRecord, Club)? in
                guard let s = session.swings(with: c).statistics(.tempoRatio), s.count >= 5, let value = s.consistency else { return nil }
                return (value, session, c)
            }
        }.max { $0.0 < $1.0 }
        if let (value, session, c) = consistent {
            result.append(Best(title: "Most consistent tempo", value: Format.percent(value), detail: "\(c.displayName), \(day(session.startDate))", session: SessionLink(id: session.id)))
        }
        // Longest run of on-target swings within a session.
        var streak = (length: 0, session: SessionRecord?.none)
        for session in sessions {
            var run = 0
            for swing in session.swings(with: club) {
                run = swing.value(.tempoRatio).map(controller.settings.targets(for: swing.club).contains(tempo:)) == true ? run + 1 : 0
                if run > streak.length { streak = (run, session) }
            }
        }
        if let session = streak.session {
            result.append(Best(title: "Longest on-target streak", value: Format.swings(streak.length), detail: day(session.startDate), session: SessionLink(id: session.id)))
        }
        for (title, kind) in [("Steadiest head", MetricKind.headStability), ("Fastest wrist rotation", .peakWristAngularVelocity)] {
            if let swing = swings.filter({ $0.metric(kind) != nil }).max(by: { $0.value(kind)! < $1.value(kind)! }) {
                result.append(Best(title: title, value: kind.formatted(swing.value(kind)!), detail: "\(swing.club.displayName), swing \(swing.index), \(day(swing.date))",
                                   session: SessionLink(id: swing.sessionID)))
            }
        }
        if let most = sessions.max(by: { $0.swings(with: club).count < $1.swings(with: club).count }) {
            result.append(Best(title: "Most swings in a session", value: "\(most.swings(with: club).count)", detail: day(most.startDate), session: SessionLink(id: most.id)))
        }
        return result
    }
}

#if DEBUG
#Preview { PreviewHost { HistoryView() } }
#endif
