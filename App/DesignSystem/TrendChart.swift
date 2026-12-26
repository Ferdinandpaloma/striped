import Charts
import SwiftUI
import SwingCore

struct TrendPoint: Identifiable, Hashable {
    let id: UUID
    let date: Date
    let value: Double
    let swings: Int

    static func points(_ kind: MetricKind, sessions: [SessionRecord], club: Club? = nil) -> [TrendPoint] {
        sessions.compactMap { session in
            session.swings(with: club).statistics(kind).map {
                TrendPoint(id: session.id, date: session.startDate, value: $0.mean, swings: $0.count)
            }
        }
        .sorted { $0.date < $1.date }
    }
}

/// Session averages over time over the usual range, with the target as dashed lines.
struct TrendChart: View {
    let kind: MetricKind
    let points: [TrendPoint]
    var usual: ClosedRange<Double>?
    var target: ClosedRange<Double>?
    @State private var selectedDate: Date?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var selected: TrendPoint? {
        selectedDate.flatMap { date in
            points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: typeSize.isAccessibilitySize ? 18 : 8) {
            let shown = selected ?? points.last
            if let shown {
                Text(kind.formatted(shown.value)).font(.figure).monospacedDigit().foregroundStyle(Palette.ink)
                Text("\(shown.date.formatted(date: .abbreviated, time: .omitted)), \(Format.swings(shown.swings))")
                    .font(.caption).foregroundStyle(Palette.inkSecondary)
            }
            Chart {
                if let usual {
                    RectangleMark(yStart: .value("Usual low", usual.lowerBound), yEnd: .value("Usual high", usual.upperBound))
                        .foregroundStyle(Palette.neutralMark.opacity(0.25))
                        .accessibilityHidden(true)
                }
                if let target {
                    ForEach(Array(Set([target.lowerBound, target.upperBound])), id: \.self) { value in
                        RuleMark(y: .value("Target", value))
                            .foregroundStyle(Palette.good)
                            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                            .accessibilityHidden(true)
                    }
                }
                ForEach(points) { point in
                    LineMark(x: .value("Date", point.date), y: .value(kind.displayName, point.value))
                        .foregroundStyle(Palette.neutralMark)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                        .accessibilityHidden(true)
                    PointMark(x: .value("Date", point.date), y: .value(kind.displayName, point.value))
                        .foregroundStyle(point.id == shown?.id ? Palette.persimmon : Palette.ink)
                        .symbolSize(point.id == shown?.id ? 110 : 64)
                        .accessibilityLabel(point.date.formatted(date: .abbreviated, time: .omitted))
                        .accessibilityValue(kind.formatted(point.value))
                }
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .chartXScale(range: .plotDimension(padding: 8))
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: typeSize.isAccessibilitySize ? 2 : 4)) { _ in
                AxisValueLabel(format: .dateTime.month(.abbreviated).day(), collisionResolution: .greedy)
            } }
            .chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                    AxisGridLine().foregroundStyle(Palette.line)
                    AxisValueLabel()
                }
            }
            .chartXSelection(value: $selectedDate)
            .frame(height: typeSize.isAccessibilitySize ? 240 : 170)
            .accessibilityLabel("\(kind.displayName), session averages")
            if usual != nil || target != nil {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) { legend }
                    VStack(alignment: .leading, spacing: 4) { legend }
                }
                .font(.caption).foregroundStyle(Palette.inkSecondary)
            }
        }
    }

    @ViewBuilder private var legend: some View {
        if usual != nil { LegendItem(color: Palette.neutralMark.opacity(0.35), text: "Your usual range") }
        if let target {
            LegendItem(color: Palette.good, text: target.lowerBound == target.upperBound
                ? "Target \(kind.formatted(target.lowerBound))" : "Target \(kind.formatted(target.lowerBound)) to \(kind.formatted(target.upperBound))")
        }
    }
}
