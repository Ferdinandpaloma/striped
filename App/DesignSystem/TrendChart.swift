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

/// Session averages over time, with the golfer's target range when there is one.
struct TrendChart: View {
    let kind: MetricKind
    let points: [TrendPoint]
    var targetRange: ClosedRange<Double>?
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
                if let targetRange {
                    RectangleMark(yStart: .value("Target low", targetRange.lowerBound), yEnd: .value("Target high", targetRange.upperBound))
                        .foregroundStyle(Palette.good.opacity(0.14))
                        .accessibilityHidden(true)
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
            if targetRange != nil {
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2).fill(Palette.good.opacity(0.3)).frame(width: 12, height: 8).accessibilityHidden(true)
                    Text("Your target range")
                }
                .font(.caption).foregroundStyle(Palette.inkSecondary)
            }
        }
    }
}
