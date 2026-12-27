import Charts
import SwiftUI
import SwingCamera
import SwingCore

/// Hip sway of the swings filmed on this visit, then the body angles of the newest one.
struct TakeReviewView: View {
    let take: PoseTake
    let sways: [CameraSway]
    let latest: Result<CameraSway, SwayProblem>?
    let needsHeight: Bool
    let handedness: Handedness
    let onRemove: (UUID) -> Void
    let onRecordAgain: () -> Void

    var body: some View {
        Page {
            if needsHeight, sways.isEmpty {
                SensorNeeded(title: "Needs your height", message: "Your height turns the picture into inches. Set it in Profile, then record again to see your sway.")
            } else if case .failure(let problem) = latest {
                SensorNeeded(title: "No sway from this take", message: problem.message)
            }
            if !sways.isEmpty { SwayChapter(sways: sways, handedness: handedness, onRemove: onRemove) }
            Button("Record another", action: onRecordAgain).buttonStyle(PrimaryButtonStyle())
            BodyAngles(take: take)
        }
    }
}

/// The hips chapter of a session, with sway from the camera in place of turn from the phone.
private struct SwayChapter: View {
    let sways: [CameraSway]
    let handedness: Handedness
    let onRemove: (UUID) -> Void
    @State private var picked: UUID?

    private var shown: [CameraSway] { sways.filter { $0.id == picked }.isEmpty ? sways : sways.filter { $0.id == picked } }

    var body: some View {
        Chapter(title: "Hips", explanation: "How far the middle of your hips moved sideways from address, seen by the camera. Your height sets the scale. It is an estimate: the pose model places your hip joints only roughly, and a camera that is not straight in front of you reads short. Compare your own swings filmed from the same spot. Turn is measured by the phone in your pocket, so it is missing here and the outlines only slide. These numbers are not saved.") {
            SwingStepper(numbered: sways.enumerated().map { ($1.id, $0 + 1) }, selection: $picked)
            StatStrip(groups: [
                .init(title: "turn", cells: [StatCell(label: "Top", note: "not measured"), StatCell(label: "Impact", note: "not measured")]),
                .init(title: "sway", cells: [cell("Top", shown.map(\.top)), cell("Impact", shown.compactMap(\.impact))]),
            ])
            HipTurnView(turns: shown.map(turn), average: average, handedness: handedness)
            if let picked, sways.contains(where: { $0.id == picked }) {
                Button("Remove this swing") { self.picked = nil; onRemove(picked) }.buttonStyle(SecondaryButtonStyle())
            }
        }
    }

    private func turn(_ sway: CameraSway) -> HipTurnView.Turn {
        HipTurnView.Turn(backswing: sway.backswing, downswing: sway.downswing ?? 0, sway: sway)
    }

    /// Only described in words; every swing is drawn.
    private var average: HipTurnView.Turn {
        func mean(_ values: [Double]) -> Double? { values.isEmpty ? nil : values.reduce(0, +) / Double(values.count) }
        return turn(CameraSway(top: mean(shown.map(\.top)) ?? 0, impact: mean(shown.compactMap(\.impact)), backswing: 0.8, downswing: 0.27, curve: []))
    }

    private func cell(_ label: String, _ inches: [Double]) -> StatCell {
        guard !inches.isEmpty else { return StatCell(label: label, note: "not seen") }
        let mean = inches.reduce(0, +) / Double(inches.count), side = mean < 0 ? -1.0 : 1
        func text(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(1))) }
        var note: String?
        if inches.count > 1 {
            // Measured in the direction of the average; a swing that went the other way counts below zero.
            let low = inches.map { $0 * side }.min()!, high = inches.map { $0 * side }.max()!
            note = low < 0 ? "\(text(low)) to \(text(high)) in." : "\(text(low))–\(text(high)) in."
        }
        return StatCell(label: label, value: text(abs(mean)), unit: "in.", qualifier: mean < 0 ? "away" : "toward", note: note)
    }
}

/// Scrubs through a recorded take, pose next to the angle it produced.
private struct BodyAngles: View {
    let take: PoseTake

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
        Chapter(title: "Body angles", explanation: "Every value is an estimate in the camera's image plane, not a 3D measurement. This take is not saved.") {
                SkeletonView(frame: take.frames[index])
                    .frame(height: 300)
                    .background(Palette.slate, in: .rect(cornerRadius: 12))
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
                        .buttonStyle(SecondaryButtonStyle())
                }

                VStack(spacing: 0) { ForEach(Series.allCases) { row($0) } }

                if points.isEmpty {
                    ContentUnavailableView("No \(series.rawValue.lowercased()) in this take", systemImage: "eye.slash",
                                           description: Text("The joints it needs were not visible."))
                } else {
                    chart
                }
                Text(series.note).font(.footnote).foregroundStyle(Palette.inkSecondary)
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
                            .foregroundStyle(Palette.inkSecondary)
                    }
                }
                Spacer()
                Text(now.map { item.text($0) } ?? "Not visible")
                    .font(now == nil ? .body : .title3.bold())
                    .foregroundStyle(now == nil ? Palette.inkSecondary : Palette.ink)
            }
            .monospacedDigit()
            .padding(.horizontal, 12)
            .frame(minHeight: 52)
            .background(item == series ? AnyShapeStyle(Palette.inset) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 10))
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
                    .lineStyle(StrokeStyle(lineWidth: 2)).foregroundStyle(Palette.backswing)
            }
            RuleMark(x: .value("Position", time)).foregroundStyle(Palette.inkSecondary)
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
