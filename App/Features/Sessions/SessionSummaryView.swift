import Charts
import SwiftUI
import SwingCore
import SwingSession

struct SessionSummaryView: View {
    let sessionID: UUID
    @Environment(PracticeController.self) private var controller
    @Environment(SessionLibrary.self) private var library

    var body: some View {
        if let session = controller.record(sessionID, in: library) {
            content(session)
        } else {
            ContentUnavailableView("Session not found", systemImage: "tray", description: Text("It may have been deleted."))
                .background(Palette.canvas.ignoresSafeArea())
        }
    }

    private func content(_ session: SessionRecord) -> some View {
        Page {
            if session.isSimulated { SimulatedBanner() }
            VStack(alignment: .leading, spacing: 4) {
                Text(session.startDate.formatted(date: .complete, time: .shortened)).font(.headline).foregroundStyle(Palette.ink)
                Text(sensorLine(session)).font(.subheadline).foregroundStyle(Palette.inkSecondary)
            }
            if session.swings.isEmpty {
                EmptyNote(title: "No swings were found", message: "Try raising swing sensitivity in Settings, and check that your watch was recording. Very short putts and chips are the hardest to spot.", symbol: "figure.golf")
                totals(session)
            } else {
                insights(session)
                totals(session)
                clubSections(session)
                highlights(session)
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeading("All swings")
                    SwingList(swings: session.swings, showsClub: Set(session.swings.map(\.club)).count > 1)
                }
            }
        }
        .navigationTitle("Session")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func sensorLine(_ session: SessionRecord) -> String {
        session.sources.isEmpty ? "No sensor details were saved" : "Recorded with " + session.sources.map(\.displayName).formatted()
    }

    private func totals(_ session: SessionRecord) -> some View {
        let rehearsals = session.swings.count - session.countedSwings.count
        let wrist = session.swings.statistics(.peakWristAngularVelocity)
        return TileGrid {
            StatTile(label: "Swings", value: "\(session.countedSwings.count)", note: rehearsals > 0 ? "Plus \(rehearsals) practice" : nil)
            StatTile(label: "Time", value: session.activeDuration > 0 ? Format.clock(session.activeDuration) : nil,
                     note: session.activeDuration > 0 ? nil : "The session was interrupted")
            StatTile(label: "Average backswing", value: session.swings.statistics(.backswingDuration).map { Format.seconds($0.mean) })
            StatTile(label: "Average downswing", value: session.swings.statistics(.downswingDuration).map { Format.seconds($0.mean) }, note: "To estimated impact")
            StatTile(label: "Average hip turn", value: session.swings.statistics(.hipTurnBackswing).map { MetricKind.hipTurnBackswing.formatted($0.mean) },
                     note: session.sources.contains(.phone) ? nil : "Needs your iPhone on you")
            StatTile(label: "Peak wrist rate", value: wrist.map { MetricKind.peakWristAngularVelocity.formatted($0.maximum) })
        }
    }

    /// Clubs are kept apart because their targets differ.
    private func clubSections(_ session: SessionRecord) -> some View {
        ForEach(Club.allCases.filter { club in session.swings.contains { $0.club == club } }) { club in
            TempoDistributionCard(club: club, tempos: session.swings(with: club).compactMap { $0.value(.tempoRatio) },
                                  target: controller.settings.targets(for: club))
        }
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

struct TempoDistributionCard: View {
    let club: Club
    let tempos: [Double]
    let target: SwingTargets
    nonisolated private static let binWidth = 0.2

    private struct Bin: Identifiable { let id: Int; let count: Int
        var lower: Double { Double(id) * TempoDistributionCard.binWidth }
    }

    var body: some View {
        let statistics = MetricStatistics(tempos)
        Card {
            Text("\(club.displayName) tempo").font(.cardHeading).accessibilityAddTraits(.isHeader)
            if let statistics {
                TileGrid {
                    figure("Average", Format.ratio(statistics.mean), "Target \(Format.ratio(target.tempoRatio))")
                    figure("Consistency", statistics.consistency.map(Format.percent) ?? "Not enough swings",
                           statistics.consistency == nil ? "Needs 3 swings" : "100% means identical swings")
                }
                if tempos.count >= 3 { chart }
                let hits = tempos.filter(target.contains(tempo:)).count
                Text("\(hits) of \(tempos.count) swings landed in your target range.").font(.subheadline).foregroundStyle(Palette.inkSecondary)
            } else {
                Text("No tempo was measured with this club.").foregroundStyle(Palette.inkSecondary)
            }
        }
    }

    private func figure(_ label: String, _ value: String, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.subheadline).foregroundStyle(Palette.inkSecondary)
            Text(value).font(.figure).monospacedDigit().foregroundStyle(Palette.ink)
            Text(note).font(.caption).foregroundStyle(Palette.inkSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var chart: some View {
        let bins = Dictionary(grouping: tempos) { Int(($0 / Self.binWidth).rounded(.down)) }.map { Bin(id: $0.key, count: $0.value.count) }.sorted { $0.id < $1.id }
        let low = min(target.tempoRatio - target.tempoTolerance, bins.first?.lower ?? 0) - 0.2
        let high = max(target.tempoRatio + target.tempoTolerance, (bins.last?.lower ?? 0) + Self.binWidth) + 0.2
        return VStack(alignment: .leading, spacing: 6) {
            Chart {
                RectangleMark(xStart: .value("Low", target.tempoRatio - target.tempoTolerance), xEnd: .value("High", target.tempoRatio + target.tempoTolerance))
                    .foregroundStyle(Palette.good.opacity(0.14)).accessibilityHidden(true)
                ForEach(bins) { bin in
                    RectangleMark(xStart: .value("From", bin.lower + 0.012), xEnd: .value("To", bin.lower + Self.binWidth - 0.012),
                                  yStart: .value("Base", 0), yEnd: .value("Swings", bin.count))
                        .foregroundStyle(Palette.ink)
                        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
                        .accessibilityLabel("Tempo \(String(format: "%.1f to %.1f", bin.lower, bin.lower + Self.binWidth))")
                        .accessibilityValue(Format.swings(bin.count))
                }
            }
            .chartXScale(domain: low...high)
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 5)) { v in
                AxisTick().foregroundStyle(Palette.neutralMark)
                if let x = v.as(Double.self) { AxisValueLabel(String(format: "%.1f", x), anchor: .top) }
            } }
            .chartYAxis { AxisMarks(values: .automatic(desiredCount: 3)) { v in
                AxisGridLine().foregroundStyle(Palette.line)
                if let n = v.as(Double.self), n == n.rounded() { AxisValueLabel(String(Int(n))) }
            } }
            .frame(height: 140)
            .accessibilityLabel("Number of swings at each tempo")
            LegendItem(color: Palette.good.opacity(0.35), text: "Your target range").font(.caption).foregroundStyle(Palette.inkSecondary)
        }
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
                Divider().overlay(Palette.line)
                Text("Drill: \(drill.name)").font(.headline)
                ForEach(Array(drill.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(index + 1)").font(.headline.width(.condensed)).foregroundStyle(Palette.persimmon)
                        Text(step).font(.body)
                    }
                    .accessibilityElement(children: .combine)
                }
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
