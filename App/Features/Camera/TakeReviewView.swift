import Charts
import SwiftUI
import SwingCamera

/// Scrubs through a recorded take, pose next to the angle it produced.
struct TakeReviewView: View {
    let take: PoseTake
    let onDiscard: () -> Void

    @State private var time = 0.0
    @State private var series = Series.leftElbow

    enum Series: String, CaseIterable, Identifiable {
        case leftElbow = "Left elbow", rightElbow = "Right elbow", shoulderTurn = "Shoulder turn"
        case shoulderTilt = "Shoulder tilt", hipTilt = "Hip tilt", torsoLean = "Torso lean", handHeight = "Hand height"
        var id: String { rawValue }

        func value(_ m: PoseMetrics) -> Double? {
            switch self {
            case .leftElbow: m.leftElbowAngle
            case .rightElbow: m.rightElbowAngle
            case .shoulderTurn: m.shoulderTurn
            case .shoulderTilt: m.shoulderTilt
            case .hipTilt: m.hipTilt
            case .torsoLean: m.torsoLean
            case .handHeight: m.handHeight
            }
        }

        var unit: String { self == .handHeight ? "Torso lengths (estimated)" : "Degrees (estimated)" }

        func text(_ value: Double, signed: Bool = false) -> String {
            let sign: FloatingPointFormatStyle<Double>.Configuration.SignDisplayStrategy = signed ? .always(includingZero: false) : .automatic
            return self == .handHeight
                ? value.formatted(.number.precision(.fractionLength(2)).sign(strategy: sign)) + " torso"
                : value.rounded().formatted(.number.precision(.fractionLength(0)).sign(strategy: sign)) + "°"
        }

        var note: String {
            switch self {
            case .leftElbow, .rightElbow: "180° is a straight arm as seen by the camera. An arm pointing towards or away from the camera reads wrong."
            case .shoulderTurn: "Estimated from how much your shoulder line narrows since the start of the take. Only meaningful when the camera faces your chest."
            case .shoulderTilt, .hipTilt: "Slope in the picture. Positive means your left side is higher."
            case .torsoLean: "Lean from vertical in the picture. Positive leans towards the right edge."
            case .handHeight: "Middle of your wrists above your hip line, as a share of your torso's length in the picture."
            }
        }
    }

    private struct Point: Identifiable {
        let id: Int
        let time, value: Double
        /// Changes at every dropout, so the chart does not draw across missing data.
        let segment: Int
    }

    private var index: Int { take.index(at: time) ?? 0 }

    private var points: [Point] {
        guard let start = take.frames.first?.timestamp else { return [] }
        var segment = 0
        var last: Double?
        return take.metrics.enumerated().compactMap { i, metrics in
            guard let value = series.value(metrics) else { return nil }
            let time = metrics.timestamp - start
            if let last, time - last > 0.15 { segment += 1 }
            last = time
            return Point(id: i, time: time, value: value, segment: segment)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SkeletonView(frame: take.frames[index])
                    .frame(height: 300)
                    .background(.black, in: .rect(cornerRadius: 16))
                    .accessibilityElement()
                    .accessibilityLabel("Pose at \(timeText)")

                HStack {
                    Button { step(-1) } label: { Image(systemName: "backward.frame.fill").frame(minWidth: 44, minHeight: 44) }
                        .accessibilityLabel("Previous frame")
                    Slider(value: $time, in: 0...max(take.duration, 0.01)) { Text("Time") }
                        .accessibilityValue(timeText)
                    Button { step(1) } label: { Image(systemName: "forward.frame.fill").frame(minWidth: 44, minHeight: 44) }
                        .accessibilityLabel("Next frame")
                }

                if let highest = take.highestHandsTime {
                    Button("Go to highest hands", systemImage: "arrow.up.to.line") { time = highest }
                        .buttonStyle(.bordered)
                }

                VStack(spacing: 0) { ForEach(Series.allCases) { row($0) } }

                if points.isEmpty {
                    ContentUnavailableView("No \(series.rawValue.lowercased()) in this take", systemImage: "eye.slash",
                                           description: Text("The joints it needs were not visible."))
                } else {
                    chart
                }
                Text(series.note).font(.footnote).foregroundStyle(.secondary)
                Label("Every value is an estimate in the camera's image plane, not a 3D measurement. This take is not saved.",
                      systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button { onDiscard() } label: {
                    Label("Record another", systemImage: "arrow.counterclockwise").frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding()
        }
    }

    /// One value at the start of the take and now. Tapping shows it in the chart.
    private func row(_ item: Series) -> some View {
        let now = item.value(take.metrics[index]), start = take.startValue(item.value)
        return Button { series = item } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.rawValue).font(.body.weight(item == series ? .semibold : .regular))
                    if let start {
                        Text("Start \(item.text(start))" + (now.map { ", change \(item.text($0 - start, signed: true))" } ?? ""))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Text(now.map { item.text($0) } ?? "Not visible")
                    .font(now == nil ? .body : .title3.bold())
                    .foregroundStyle(now == nil ? .secondary : .primary)
            }
            .monospacedDigit()
            .padding(.horizontal, 12)
            .frame(minHeight: 52)
            .background(item == series ? AnyShapeStyle(.tint.opacity(0.15)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 10))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(item == series ? .isSelected : [])
        .accessibilityHint("Shows it in the chart")
    }

    private var chart: some View {
        Chart {
            ForEach(points) {
                LineMark(x: .value("Time", $0.time), y: .value(series.rawValue, $0.value), series: .value("Segment", $0.segment))
                    .lineStyle(StrokeStyle(lineWidth: 2))
            }
            RuleMark(x: .value("Position", time)).foregroundStyle(.secondary)
        }
        .chartXScale(domain: 0...max(take.duration, 0.01))
        .chartXAxisLabel("Seconds")
        .chartYAxisLabel(series.unit)
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle().fill(.clear).contentShape(.rect)
                    .gesture(DragGesture(minimumDistance: 8).onChanged { drag in
                        guard let plot = proxy.plotFrame,
                              let value: Double = proxy.value(atX: drag.location.x - geometry[plot].minX) else { return }
                        time = min(max(0, value), take.duration)
                    })
            }
        }
        .frame(height: 200)
        .accessibilityLabel("\(series.rawValue) over time")
    }

    private var timeText: String { String(format: "%.2f seconds", time) }

    private func step(_ delta: Int) {
        let target = min(max(0, index + delta), take.frames.count - 1)
        time = take.frames[target].timestamp - take.frames[0].timestamp
    }
}
