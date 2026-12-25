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
        case shoulderTilt = "Shoulder tilt", hipTilt = "Hip tilt", torsoLean = "Torso lean"
        var id: String { rawValue }

        func value(_ m: PoseMetrics) -> Double? {
            switch self {
            case .leftElbow: m.leftElbowAngle
            case .rightElbow: m.rightElbowAngle
            case .shoulderTurn: m.shoulderTurn
            case .shoulderTilt: m.shoulderTilt
            case .hipTilt: m.hipTilt
            case .torsoLean: m.torsoLean
            }
        }

        var note: String {
            switch self {
            case .leftElbow, .rightElbow: "180° is a straight arm as seen by the camera. An arm pointing towards or away from the camera reads wrong."
            case .shoulderTurn: "Estimated from how much your shoulder line narrows since the start of the take. Only meaningful when the camera faces your chest."
            case .shoulderTilt, .hipTilt: "Slope in the picture. Positive means your left side is higher."
            case .torsoLean: "Lean from vertical in the picture. Positive leans towards the right edge."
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

                HStack(alignment: .firstTextBaseline) {
                    Picker("Angle", selection: $series) {
                        ForEach(Series.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Spacer()
                    Text(series.value(take.metrics[index]).map { "\(Int($0.rounded()))°" } ?? "Not visible")
                        .font(.title2.bold())
                        .monospacedDigit()
                }

                if points.isEmpty {
                    ContentUnavailableView("No \(series.rawValue.lowercased()) in this take", systemImage: "eye.slash",
                                           description: Text("The joints it needs were not visible."))
                } else {
                    chart
                }
                Text(series.note).font(.footnote).foregroundStyle(.secondary)
                Label("Every angle is a 2D estimate from a single camera, not a 3D measurement. This take is not saved.",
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
        .chartYAxisLabel("Degrees (estimated)")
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
