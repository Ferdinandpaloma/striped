import SwiftUI
import SwingCore
import SwingSession

extension UsualRange {
    var range: ClosedRange<Double> { min(low, high)...max(low, high) }
    var rangeText: String { "\(kind.formatted(range.lowerBound)) to \(kind.formatted(range.upperBound))" }
}

extension UsualRange.Trend {
    var title: String {
        switch self {
        case .same: "Same"
        case .steadier: "Steadier"
        case .drifting: "Drifting"
        }
    }
    var symbol: String {
        switch self {
        case .same: "equal"
        case .steadier: "arrow.right.and.line.vertical.and.arrow.left"
        case .drifting: "arrow.left.and.line.vertical.and.arrow.right"
        }
    }
    var tone: StatusChip.Tone {
        switch self {
        case .same: .neutral
        case .steadier: .good
        case .drifting: .caution
        }
    }
    var explanation: String {
        switch self {
        case .same: "Your latest session was much like the ones before it."
        case .steadier: "Your swings varied less in your latest session than before."
        case .drifting: "Your latest session moved away from what is usual for you."
        }
    }
}

/// The usual range as a shaded band on a line, the average as a tick and one value as a dot.
struct UsualBand: View {
    let usual: UsualRange
    let value: Double?

    var body: some View {
        Canvas { context, size in
            let values = [usual.range.lowerBound, usual.range.upperBound, usual.average] + (value.map { [$0] } ?? [])
            let width = max(values.max()! - values.min()!, abs(usual.average) * 0.02, 1e-6)
            let start = values.min()! - width * 0.2, span = width * 1.4
            func x(_ value: Double) -> Double { 7 + (value - start) / span * (size.width - 14) }
            let y = size.height / 2
            let pen = Pen(context: context)
            pen.line([CGPoint(x: 2, y: y), CGPoint(x: size.width - 2, y: y)], Palette.line, width: 2)
            pen.roundedRect(CGRect(x: x(usual.range.lowerBound), y: y - 6, width: max(4, x(usual.range.upperBound) - x(usual.range.lowerBound)), height: 12),
                            4, fill: Palette.neutralMark.opacity(0.45))
            pen.line([CGPoint(x: x(usual.average), y: y - 6), CGPoint(x: x(usual.average), y: y + 6)], Palette.ink, width: 2)
            if let value {
                pen.dot(CGPoint(x: x(value), y: y), 7, Palette.card)
                pen.dot(CGPoint(x: x(value), y: y), 5.5, Palette.downswing)
            }
        }
        .frame(height: 18)
        .accessibilityHidden(true)
    }
}

struct UsualBandLegend: View {
    var marker = "Latest session"
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { items }
            VStack(alignment: .leading, spacing: 4) { items }
        }
        .font(.caption).foregroundStyle(Palette.inkSecondary)
    }
    @ViewBuilder private var items: some View {
        LegendItem(color: Palette.neutralMark.opacity(0.45), text: "Your usual range")
        HStack(spacing: 6) {
            Circle().fill(Palette.downswing).frame(width: 9, height: 9).accessibilityHidden(true)
            Text(marker)
        }
    }
}

struct UsualRow: View {
    let usual: UsualRange
    var title: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title ?? usual.kind.displayName).font(.subheadline).foregroundStyle(Palette.inkSecondary)
            ViewThatFits(in: .horizontal) {
                HStack { average; Spacer(minLength: 8); trend }
                VStack(alignment: .leading, spacing: 6) { average; trend }
            }
            UsualBand(usual: usual, value: usual.latest)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(usual.kind.displayName)
        .accessibilityValue([
            "average \(usual.kind.formatted(usual.average))", "usual range \(usual.rangeText)",
            usual.latest.map { "latest session \(usual.kind.formatted($0))" }, usual.trend?.title,
        ].compactMap { $0 }.joined(separator: ", "))
    }

    private var average: some View {
        Text(usual.kind.formatted(usual.average)).font(.figure).monospacedDigit().foregroundStyle(Palette.ink)
    }
    @ViewBuilder private var trend: some View {
        if let trend = usual.trend { StatusChip(text: trend.title, symbol: trend.symbol, tone: trend.tone) }
    }
}

/// Usual ranges for one scope, then measurements that still need sessions, then bests.
struct ProgressSections: View {
    let sessions: [SessionRecord]
    let scope: ProgressScope
    @Environment(PracticeController.self) private var controller

    var body: some View {
        let scoped = scope.sessions(in: sessions)
        if scoped.isEmpty {
            Section {
                ContentUnavailableView("No swings to compare yet", systemImage: "chart.xyaxis.line",
                                       description: Text("Practice with \(scope == .fullSwings ? "any full-swing club" : scope.title.lowercased()) and your usual numbers appear here."))
            }
            .listRowBackground(Color.clear)
        } else {
            let usual = controller.usual(for: scope.stroke, in: scoped)
            if controller.settings.useSimulatedSensors {
                Section { SimulatedBanner(text: "These numbers come from simulated sessions.") }
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            }
            if usual.isEmpty {
                Section {
                    Text("Your usual ranges appear after a few sessions with the same kind of swing. Until then, each measurement shows its average.")
                        .font(.subheadline).foregroundStyle(Palette.inkSecondary)
                }
                .listRowBackground(Palette.card)
            } else {
                Section { UsualBandLegend() }.listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
            }
            ForEach(MetricGroup.allCases) { group in
                let ranges = MetricKind.displayOrder.filter { $0.group == group }.compactMap { kind in usual.first { $0.kind == kind } }
                if !ranges.isEmpty {
                    Section(heading: group.title) {
                        ForEach(ranges) { range in
                            NavigationLink(value: MeasurementLink(kind: range.kind, scope: scope)) { UsualRow(usual: range) }
                        }
                    }
                    .listRowBackground(Palette.card)
                }
            }
            learning(scoped, known: Set(usual.map(\.kind)))
            BestsSection(sessions: scoped)
        }
    }

    @ViewBuilder private func learning(_ scoped: [SessionRecord], known: Set<MetricKind>) -> some View {
        let swings = scoped.flatMap(\.swings)
        let kinds = MetricKind.displayOrder.filter { !known.contains($0) && swings.statistics($0) != nil }
        if !kinds.isEmpty {
            Section(heading: known.isEmpty ? "Averages so far" : "Needs more sessions") {
                ForEach(kinds) { kind in
                    NavigationLink(value: MeasurementLink(kind: kind, scope: scope)) {
                        LabeledContent(kind.displayName, value: kind.formatted(swings.statistics(kind)!.mean)).monospacedDigit()
                    }
                }
            }
            .listRowBackground(Palette.card)
        }
    }
}

private struct BestsSection: View {
    let sessions: [SessionRecord]
    @Environment(PracticeController.self) private var controller

    private struct Best: Identifiable { let title: String, value: String, detail: String, session: SessionLink; var id: String { title } }

    var body: some View {
        Section(heading: "Personal bests") {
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
        }
        .listRowBackground(Palette.card)
    }

    private var bests: [Best] {
        var result: [Best] = []
        func day(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .omitted) }

        let consistent = sessions.flatMap { session in
            Club.allCases.compactMap { club -> (Double, SessionRecord, Club)? in
                guard let s = session.swings(with: club).statistics(.tempoRatio), s.count >= 5, let value = s.consistency else { return nil }
                return (value, session, club)
            }
        }.max { $0.0 < $1.0 }
        if let (value, session, club) = consistent {
            result.append(Best(title: "Most consistent tempo", value: Format.percent(value), detail: "\(club.displayName), \(day(session.startDate))", session: SessionLink(id: session.id)))
        }
        // Longest run of on-target swings within a session.
        var streak = (length: 0, session: SessionRecord?.none)
        for session in sessions {
            var run = 0
            for swing in session.countedSwings {
                run = swing.value(.tempoRatio).map(controller.settings.targets(for: swing.club).contains(tempo:)) == true ? run + 1 : 0
                if run > streak.length { streak = (run, session) }
            }
        }
        if let session = streak.session {
            result.append(Best(title: "Longest on-target streak", value: Format.swings(streak.length), detail: day(session.startDate), session: SessionLink(id: session.id)))
        }
        let swings = sessions.flatMap(\.countedSwings)
        for (title, kind) in [("Steadiest head", MetricKind.headStability), ("Fastest wrist rotation", .peakWristAngularVelocity)] {
            if let swing = swings.filter({ $0.metric(kind) != nil }).max(by: { $0.value(kind)! < $1.value(kind)! }) {
                result.append(Best(title: title, value: kind.formatted(swing.value(kind)!), detail: "\(swing.club.displayName), swing \(swing.index), \(day(swing.date))",
                                   session: SessionLink(id: swing.sessionID)))
            }
        }
        if let most = sessions.max(by: { $0.countedSwings.count < $1.countedSwings.count }) {
            result.append(Best(title: "Most swings in a session", value: "\(most.countedSwings.count)", detail: day(most.startDate), session: SessionLink(id: most.id)))
        }
        return result
    }
}

/// One measurement over time, with its usual range and target.
struct MeasurementView: View {
    let link: MeasurementLink
    @Environment(PracticeController.self) private var controller
    @Environment(SessionLibrary.self) private var library
    @Environment(Router.self) private var router
    @State private var pickedClub: Club?

    var body: some View {
        let sessions = link.scope.sessions(in: library.included(controller.settings))
        let usual = controller.usual(for: link.scope.stroke, in: sessions).first { $0.kind == link.kind }
        let points = TrendPoint.points(link.kind, sessions: sessions)
        let clubs = Club.allCases.filter { club in link.scope.contains(club) && sessions.contains { $0.swings.contains { $0.club == club } } }
        let club = pickedClub ?? (clubs.contains(router.club) ? router.club : clubs.first)
        Page {
            VStack(alignment: .leading, spacing: 6) {
                Text(link.kind.displayName).font(.figureLarge).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
                Text(link.kind.explanation).foregroundStyle(Palette.inkSecondary)
            }
            if let usual {
                Card(spacing: 12) {
                    UsualRow(usual: usual, title: "Your average")
                    UsualBandLegend()
                    Text("Usually \(usual.rangeText), from \(usual.sessionCount) \(usual.sessionCount == 1 ? "session" : "sessions").").foregroundStyle(Palette.ink)
                    if let trend = usual.trend { Text(trend.explanation).font(.subheadline).foregroundStyle(Palette.inkSecondary) }
                }
            }
            Card {
                Text("Session averages").font(.cardHeading).accessibilityAddTraits(.isHeader)
                if points.isEmpty {
                    Text("No session has measured this yet.").foregroundStyle(Palette.inkSecondary)
                } else {
                    TrendChart(kind: link.kind, points: points, usual: usual?.range,
                               target: club.flatMap { MetricTarget(link.kind)?.range(controller.settings.targets(for: $0)) })
                    if points.count == 1 {
                        Text("One more session starts a trend.").font(.subheadline).foregroundStyle(Palette.inkSecondary)
                    }
                }
            }
            if let target = MetricTarget(link.kind), let club {
                Card(spacing: 12) {
                    Text("Your target").font(.cardHeading).accessibilityAddTraits(.isHeader)
                    if clubs.count > 1 {
                        Picker("Club", selection: Binding(get: { club }, set: { pickedClub = $0 })) { ForEach(clubs) { Text($0.displayName).tag($0) } }
                            .labelsHidden().accessibilityLabel("Club")
                    }
                    TargetControls(club: club, target: target)
                    if let usual { Button("Use my average, \(link.kind.formatted(usual.average))") { target.set(usual.average, club: club, controller: controller) }.font(.headline).frame(minHeight: 44) }
                }
            }
            let drills = controller.drills.filter { $0.metric == link.kind && $0.suits(link.scope.stroke) }
            if !drills.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeading("Drills that help")
                    DrillList(drills: drills)
                }
            }
        }
        .navigationTitle(link.scope.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

#if DEBUG
#Preview("Usual rows") {
    let rows = [
        UsualRange(kind: .tempoRatio, average: 3.1, low: 2.9, high: 3.3, sessionCount: 6, latest: 3.5, trend: .drifting),
        UsualRange(kind: .hipTurnBackswing, average: 42, low: 38, high: 46, sessionCount: 6, latest: 43, trend: .same),
        UsualRange(kind: .backswingDuration, average: 0.8, low: 0.76, high: 0.84, sessionCount: 4, latest: 0.79, trend: .steadier),
    ]
    List(rows) { UsualRow(usual: $0) }
}
#endif
