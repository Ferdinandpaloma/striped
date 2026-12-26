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
            Text(note + (points.last.map { $0.run > 0 } == true ? ". Breaks in the line are gaps in the recording" : ""))
                .font(.caption).foregroundStyle(Palette.inkSecondary)
            Chart {
                RectangleMark(xStart: .value("Takeaway", 0), xEnd: .value("Top", motion.relative(.top)))
                    .foregroundStyle(Palette.backswing.opacity(0.13)).accessibilityHidden(true)
                RectangleMark(xStart: .value("Top", motion.relative(.top)), xEnd: .value("Impact", motion.relative(.impact)))
                    .foregroundStyle(Palette.downswing.opacity(0.15)).accessibilityHidden(true)
                RectangleMark(xStart: .value("Earliest impact", motion.relative(.impact) - SwingMotion.impactBlur),
                              xEnd: .value("Latest impact", motion.relative(.impact) + SwingMotion.impactBlur))
                    .foregroundStyle(Palette.neutralMark.opacity(0.35)).accessibilityHidden(true)
                ForEach(points) { point in
                    LineMark(x: .value("Seconds from takeaway", point.time), y: .value(title, point.value), series: .value("Run", point.run))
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
            AxisMarks(values: .automatic(desiredCount: 3)) { value in
                AxisGridLine().foregroundStyle(Palette.line)
                // One width, so stacked charts share a time axis.
                if let number = value.as(Double.self) {
                    AxisValueLabel { Text(number, format: .number.precision(.fractionLength(0))).frame(width: 40, alignment: .leading) }
                }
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

/// Play button, the swing's phases to scale, and the playhead that every chart and drawing on the screen follows.
struct PhaseScrubber: View {
    let timeline: SwingTimeline
    let span: ClosedRange<Double>
    let playhead: Playhead

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Button { playhead.toggle(over: span) } label: {
                    Image(systemName: playhead.isPlaying ? "pause.fill" : "play.fill").font(.title3)
                        .foregroundStyle(Palette.onPersimmon).frame(width: 48, height: 48)
                        .background(Palette.persimmon, in: .circle)
                }
                .accessibilityLabel(playhead.isPlaying ? "Pause" : "Play at quarter speed")
                bar
            }
            HStack {
                Text(phase.displayName).fontWeight(.semibold).foregroundStyle(Palette.ink)
                Spacer()
                Text(String(format: "%.2f s", playhead.time)).monospacedDigit().foregroundStyle(Palette.inkSecondary)
            }
            .font(.subheadline).accessibilityHidden(true)
        }
    }

    private var bar: some View {
        GeometryReader { proxy in
            let width = proxy.size.width, length = span.upperBound - span.lowerBound
            let x = { (time: Double) in (min(max(time, span.lowerBound), span.upperBound) - span.lowerBound) / length * width }
            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    ForEach(PhaseSegment.all(timeline, from: span.lowerBound)) { segment in
                        Rectangle().fill(segment.color).frame(width: max(0, x(segment.start + segment.duration) - x(segment.start)))
                    }
                }
                .frame(height: 26)
                .clipShape(.rect(cornerRadius: 6))
                let impact = timeline.impact - timeline.takeaway
                Rectangle().fill(Palette.card.opacity(0.55))
                    .frame(width: SwingMotion.impactBlur * 2 / length * width, height: 26).offset(x: x(impact - SwingMotion.impactBlur))
                Capsule().fill(Palette.ink).stroke(Palette.card, lineWidth: 2).frame(width: 8, height: 44).offset(x: x(playhead.time) - 4)
            }
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                playhead.stop()
                playhead.time = min(max(span.lowerBound + drag.location.x / width * length, span.lowerBound), span.upperBound)
            })
        }
        .frame(height: 48)
        .accessibilityElement()
        .accessibilityLabel("Position in swing")
        .accessibilityValue("\(phase.displayName), \(String(format: "%.2f", playhead.time)) seconds from takeaway")
        .accessibilityAdjustableAction { direction in
            playhead.stop()
            let step = direction == .increment ? 0.1 : -0.1
            playhead.time = min(max(playhead.time + step, span.lowerBound), span.upperBound)
        }
    }

    private var phase: SwingPhase { timeline.phase(at: playhead.time + timeline.takeaway) ?? .finish }
}

private struct PhaseSegment: Identifiable {
    let id: SwingPhase
    /// Seconds from takeaway.
    let start: Double
    let duration: Double
    let color: Color

    /// `from` adds the still moment before takeaway.
    static func all(_ t: SwingTimeline, from: Double = 0) -> [PhaseSegment] {
        let zero = t.takeaway
        return [
            PhaseSegment(id: .address, start: from, duration: -from, color: Palette.line),
            PhaseSegment(id: .takeaway, start: 0, duration: t.backswing - zero, color: Palette.backswing.opacity(0.65)),
            PhaseSegment(id: .backswing, start: t.backswing - zero, duration: t.top - t.backswing, color: Palette.backswing),
            PhaseSegment(id: .transition, start: t.top - zero, duration: t.downswing - t.top, color: Palette.downswing.opacity(0.65)),
            PhaseSegment(id: .downswing, start: t.downswing - zero, duration: t.impact - t.downswing, color: Palette.downswing),
            PhaseSegment(id: .followThrough, start: t.impact - zero, duration: t.finish - t.impact, color: Palette.neutralMark),
        ].filter { $0.duration > 0.0005 }
    }
}

/// Length of each phase. Tapping one moves the playhead there.
struct PhaseList: View {
    let timeline: SwingTimeline
    let playhead: Playhead

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(PhaseSegment.all(timeline)) { segment in
                Button { playhead.stop(); playhead.time = segment.start } label: {
                    HStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 3).fill(segment.color).frame(width: 14, height: 14)
                        Text(segment.id.displayName).foregroundStyle(Palette.ink)
                        Spacer()
                        Text(Format.seconds(segment.duration)).monospacedDigit().foregroundStyle(Palette.inkSecondary)
                    }
                    .font(.subheadline).frame(minHeight: 36).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Moves the timeline to this phase")
            }
            Text("Impact is estimated from wrist motion, so times after the top can be off by a few hundredths of a second. The pale band shows that.")
                .font(.caption).foregroundStyle(Palette.inkSecondary)
        }
    }
}
