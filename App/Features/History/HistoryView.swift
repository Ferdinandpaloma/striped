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
    @State private var pickedScope: ProgressScope?
    @State private var pendingDeletion: SessionRecord?

    /// Real and simulated sessions are never mixed.
    private var finished: [SessionRecord] { library.included(controller.settings).filter { $0.endDate != nil } }

    /// Follows the latest session until the golfer picks something.
    private var scope: ProgressScope {
        pickedScope ?? finished.first.map { $0.club.stroke == .full ? .fullSwings : .club($0.club) } ?? .fullSwings
    }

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
                    if mode == .sessions {
                        Picker("Dates", selection: $period) { ForEach(Period.allCases) { Text($0.rawValue).tag($0) } }
                        Picker("Club", selection: $club) {
                            Text("All clubs").tag(Club?.none)
                            ForEach(Club.allCases) { Text($0.displayName).tag(Club?.some($0)) }
                        }
                    } else {
                        Picker("Swings", selection: Binding(get: { scope }, set: { pickedScope = $0 })) {
                            ForEach(ProgressScope.all) { Text($0.title).tag($0) }
                        }
                    }
                }
                .listRowBackground(Palette.card)
                if let error = library.loadError {
                    Section { Label(error, systemImage: "exclamationmark.triangle") }
                } else if mode == .sessions { sessionList } else {
                    ProgressSections(sessions: finished, scope: scope)
                }
            }
            .listSectionSpacing(14)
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

#if DEBUG
#Preview { PreviewHost { HistoryView() } }
#endif
