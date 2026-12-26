import SwiftUI
import SwingCore
import WidgetKit

struct LastSessionWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshot.widgetKind, provider: SnapshotProvider()) { entry in
            LastSessionView(snapshot: entry.snapshot).containerBackground(Palette.card, for: .widget)
        }
        .configurationDisplayName("Last session")
        .description("Your latest tempo, swing count and goal.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

private struct SnapshotEntry: TimelineEntry {
    let date: Date
    /// Empty until the app has saved a real session.
    let snapshot: WidgetSnapshot
}

private struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry { SnapshotEntry(date: Date(), snapshot: WidgetSnapshot()) }
    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) { completion(current) }
    /// The app asks for a reload when something changes, so the entry never expires.
    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        completion(Timeline(entries: [current], policy: .never))
    }
    private var current: SnapshotEntry { SnapshotEntry(date: Date(), snapshot: WidgetSnapshot.load() ?? WidgetSnapshot()) }
}

private struct LastSessionView: View {
    let snapshot: WidgetSnapshot
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryInline: inline
        case .accessoryCircular: circular
        case .accessoryRectangular: rectangular
        case .systemMedium: medium
        default: small
        }
    }

    private var tempo: String? { snapshot.session?.tempoRatio.map { String(format: "%.1f:1", $0) } }
    private var spokenTempo: String {
        snapshot.session?.tempoRatio.map { String(format: "Average tempo %.1f to 1", $0) } ?? "No tempo"
    }
    private func swings(_ count: Int) -> String { count == 1 ? "1 swing" : "\(count) swings" }

    // MARK: Lock Screen

    @ViewBuilder private var inline: some View {
        if let session = snapshot.session {
            Label([tempo, swings(session.swingCount)].compactMap { $0 }.joined(separator: ", "), systemImage: "figure.golf")
        } else { Label("No swings yet", systemImage: "figure.golf") }
    }

    /// The ring is the goal's current set; without a goal there is only the figure.
    @ViewBuilder private var circular: some View {
        let figure = VStack(spacing: 0) {
            Image(systemName: "figure.golf").font(.caption2)
            Text(tempo ?? "–").font(.system(.headline, design: .serif)).minimumScaleFactor(0.6).lineLimit(1)
        }
        Group {
            if let goal = snapshot.goal {
                Gauge(value: goal.isComplete ? 1 : Double(min(goal.hits, goal.requiredHits)) / Double(max(1, goal.requiredHits))) { figure } currentValueLabel: { figure }
                    .gaugeStyle(.accessoryCircularCapacity)
            } else {
                ZStack { AccessoryWidgetBackground(); figure }
            }
        }
        .widgetAccentable()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(snapshot.goal.map { "\(spokenTempo). \(spoken($0))" } ?? spokenTempo)
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let session = snapshot.session {
                Text(session.clubName).font(.headline).widgetAccentable().lineLimit(1)
                Text([tempo, swings(session.swingCount)].compactMap { $0 }.joined(separator: ", ")).monospacedDigit()
                if let goal = snapshot.goal { Text(short(goal)).foregroundStyle(.secondary) }
                else { Text(session.date, format: .dateTime.weekday().day().month()).foregroundStyle(.secondary) }
            } else {
                Text("Swingwright").font(.headline).widgetAccentable()
                Text("No swings yet").foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: Home Screen

    @ViewBuilder private var small: some View {
        if let session = snapshot.session {
            VStack(alignment: .leading, spacing: 4) {
                heading(session)
                Spacer(minLength: 0)
                figures(session)
                Spacer(minLength: 0)
                if let goal = snapshot.goal { goalLine(goal) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } else { empty }
    }

    @ViewBuilder private var medium: some View {
        if let session = snapshot.session {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    heading(session)
                    Spacer(minLength: 0)
                    figures(session)
                    if let ratio = session.tempoRatio { TempoBar(backswing: ratio, downswing: 1, height: 8) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 8) {
                    if let path = session.path {
                        PathSketchView(path: path, backswing: Palette.backswing, downswing: Palette.downswing)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else { Spacer(minLength: 0) }
                    if let goal = snapshot.goal { goalLine(goal) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else { empty }
    }

    private func heading(_ session: WidgetSnapshot.Session) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(session.clubName).font(.system(.headline, design: .serif)).foregroundStyle(Palette.ink)
            Text(session.date, format: .dateTime.weekday().day().month()).font(.caption).foregroundStyle(Palette.inkSecondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    private func figures(_ session: WidgetSnapshot.Session) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(tempo ?? "No tempo")
                .font(.system(.largeTitle, design: .serif, weight: .semibold)).monospacedDigit().foregroundStyle(Palette.ink)
                .accessibilityLabel(spokenTempo)
            Text(swings(session.swingCount)).font(.subheadline).foregroundStyle(Palette.inkSecondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }

    @ViewBuilder private func goalLine(_ goal: WidgetSnapshot.Goal) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(goal.isComplete ? "\(goal.title): done" : goal.title).font(.caption).foregroundStyle(Palette.inkSecondary)
                .lineLimit(1).minimumScaleFactor(0.8)
            if !goal.isComplete { GoalMarks(set: goal.currentSet, hit: Palette.good, miss: Palette.caution, size: 9) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken(goal))
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: "figure.golf").font(.title2).foregroundStyle(Palette.persimmon).accessibilityHidden(true)
            Text("No swings yet").font(.headline).foregroundStyle(Palette.ink)
            Text("Your last session shows here.").font(.caption).foregroundStyle(Palette.inkSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func short(_ goal: WidgetSnapshot.Goal) -> String {
        goal.isComplete ? "Goal complete" : "Level \(goal.level): \(goal.hits) of \(goal.requiredHits) hits"
    }
    private func spoken(_ goal: WidgetSnapshot.Goal) -> String { "\(goal.title). \(short(goal))" }
}
