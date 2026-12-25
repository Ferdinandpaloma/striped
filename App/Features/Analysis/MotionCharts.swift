import Charts
import SwiftUI
import SwingCore

struct MotionChart: View {
    let title: String
    let unit: String
    let note: String
    let points: [MotionPoint]
    let motion: SwingMotion
    let playhead: Playhead

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.cardHeading).foregroundStyle(Palette.ink)
                Spacer()
                PlayheadValue(points: points, unit: unit, playhead: playhead)
            }
            Text(note).font(.caption).foregroundStyle(Palette.inkSecondary)
            Chart {
                RectangleMark(xStart: .value("Takeaway", 0), xEnd: .value("Top", motion.relative(.top)))
                    .foregroundStyle(Palette.backswing.opacity(0.13)).accessibilityHidden(true)
                RectangleMark(xStart: .value("Top", motion.relative(.top)), xEnd: .value("Impact", motion.relative(.impact)))
                    .foregroundStyle(Palette.downswing.opacity(0.15)).accessibilityHidden(true)
                ForEach(points) { point in
                    LineMark(x: .value("Seconds from takeaway", point.time), y: .value(title, point.value))
                        .foregroundStyle(Palette.ink)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineJoin: .round))
                }
            }
            .chartXScale(domain: motion.span)
            .motionAxes()
            .chartXSelection(value: Binding(get: { nil }, set: { (value: Double?) in
                if let value { playhead.stop(); playhead.time = min(max(value, motion.span.lowerBound), motion.span.upperBound) }
            }))
            .chartOverlay { PlayheadLine(proxy: $0, points: points, playhead: playhead) }
            .frame(height: 130)
            .accessibilityLabel("\(title) over time")
        }
    }
}

extension View {
    func motionAxes() -> some View {
        chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { value in
                AxisTick().foregroundStyle(Palette.neutralMark)
                if let t = value.as(Double.self) { AxisValueLabel(String(format: "%.1f s", t), anchor: .top) }
            }
        }
        .chartYAxis {
            AxisMarks(values: .automatic(desiredCount: 3)) { _ in
                AxisGridLine().foregroundStyle(Palette.line)
                AxisValueLabel()
            }
        }
    }
}

private struct PlayheadLine: View {
    let proxy: ChartProxy
    let points: [MotionPoint]
    let playhead: Playhead
    var body: some View {
        GeometryReader { geometry in
            if let anchor = proxy.plotFrame, let x = proxy.position(forX: playhead.time) {
                let frame = geometry[anchor]
                Rectangle().fill(Palette.persimmon).frame(width: 1.5, height: frame.height)
                    .position(x: frame.minX + x, y: frame.midY)
                if let value = points.value(at: playhead.time), let y = proxy.position(forY: value) {
                    Circle().fill(Palette.persimmon).stroke(Palette.card, lineWidth: 2).frame(width: 11, height: 11)
                        .position(x: frame.minX + x, y: frame.minY + y)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct PlayheadValue: View {
    let points: [MotionPoint]
    let unit: String
    let playhead: Playhead
    var body: some View {
        Text(points.value(at: playhead.time).map { String(format: "%.0f", $0) + unit } ?? "No data here")
            .font(.headline).monospacedDigit().foregroundStyle(Palette.ink)
    }
}

struct PlaybackControls: View {
    let motion: SwingMotion
    @Bindable var playhead: Playhead

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button { playhead.toggle(over: motion.span) } label: {
                    Image(systemName: playhead.isPlaying ? "pause.fill" : "play.fill").font(.title3)
                        .foregroundStyle(Palette.onPersimmon).frame(width: 48, height: 48)
                        .background(Palette.persimmon, in: .circle)
                }
                .accessibilityLabel(playhead.isPlaying ? "Pause" : "Play at quarter speed")
                Slider(value: $playhead.time, in: motion.span) { editing in if editing { playhead.stop() } }
                    .accessibilityLabel("Position in swing")
                    .accessibilityValue("\(phaseName), \(String(format: "%.2f", playhead.time)) seconds from takeaway")
            }
            HStack {
                Text(phaseName).fontWeight(.semibold).foregroundStyle(Palette.ink)
                Spacer()
                Text(String(format: "%.2f s", playhead.time)).monospacedDigit().foregroundStyle(Palette.inkSecondary)
            }
            .font(.subheadline).accessibilityHidden(true)
        }
    }

    private var phaseName: String { motion.timeline.phase(at: playhead.time + motion.timeline.takeaway)?.displayName ?? "Outside the swing" }
}

/// Takeaway to finish, drawn to scale, with tappable moments.
struct PhaseBar: View {
    let timeline: SwingTimeline
    let onSelect: (Double) -> Void

    private struct Segment: Identifiable { let id: SwingPhase; let duration: Double; let color: Color }

    private var segments: [Segment] {
        [Segment(id: .takeaway, duration: timeline.backswing - timeline.takeaway, color: Palette.backswing.opacity(0.65)),
         Segment(id: .backswing, duration: timeline.top - timeline.backswing, color: Palette.backswing),
         Segment(id: .transition, duration: timeline.downswing - timeline.top, color: Palette.downswing.opacity(0.65)),
         Segment(id: .downswing, duration: timeline.impact - timeline.downswing, color: Palette.downswing),
         Segment(id: .followThrough, duration: timeline.finish - timeline.impact, color: Palette.neutralMark)]
            .filter { $0.duration > 0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            GeometryReader { proxy in
                let total = max(0.001, segments.reduce(0) { $0 + $1.duration })
                let width = proxy.size.width - CGFloat(segments.count - 1) * 2
                HStack(spacing: 2) {
                    ForEach(segments) { Rectangle().fill($0.color).frame(width: max(1, width * $0.duration / total)) }
                }
            }
            .frame(height: 22)
            .clipShape(.rect(cornerRadius: 5))
            .accessibilityElement()
            .accessibilityLabel("Swing phases")
            .accessibilityValue(segments.map { "\($0.id.displayName) \(Format.seconds($0.duration))" }.joined(separator: ", "))
            ForEach(segments) { segment in
                Button { onSelect(timeline[segment.id] - timeline.takeaway) } label: {
                    HStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 3).fill(segment.color).frame(width: 14, height: 14)
                        Text(segment.id.displayName).foregroundStyle(Palette.ink)
                        Spacer()
                        Text(Format.seconds(segment.duration)).monospacedDigit().foregroundStyle(Palette.inkSecondary)
                    }
                    .font(.subheadline).frame(minHeight: 32).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Moves the timeline to this phase")
            }
            Text("Impact is estimated from wrist motion, so times after the top can be off by a few hundredths of a second.")
                .font(.caption).foregroundStyle(Palette.inkSecondary)
        }
    }
}
