import SwiftUI
import SwingCore
import WidgetKit

@main
struct SwingwrightWidgets: WidgetBundle {
    var body: some Widget {
        PracticeLiveActivity()
        LastSessionWidget()
    }
}

struct PracticeLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PracticeActivityAttributes.self) { context in
            LockScreenView(state: context.state, isSimulated: context.attributes.isSimulated, isStale: context.isStale)
                .activityBackgroundTint(Palette.slate)
                .activitySystemActionForegroundColor(Palette.onSlate)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Readout(label: "Swings", value: "\(context.state.swingCount)")
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Readout(label: "Tempo", value: context.state.tempoText, alignment: .trailing)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.clubName).font(.caption).foregroundStyle(Palette.onSlateSecondary).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 6) {
                        HStack(spacing: 12) {
                            if let path = context.state.path { SlatePath(path: path).frame(height: 36) }
                            VStack(alignment: .leading, spacing: 6) {
                                if let ratio = context.state.tempoRatio { SlateTempoBar(ratio: ratio) }
                                GoalLine(state: context.state)
                            }
                        }
                        HStack {
                            StatusLine(state: context.state, isSimulated: context.attributes.isSimulated)
                            Spacer()
                            ElapsedText(state: context.state)
                        }
                        .font(.caption)
                    }
                }
            } compactLeading: {
                Label("\(context.state.swingCount)", systemImage: "figure.golf")
                    .monospacedDigit()
                    .foregroundStyle(Palette.slateDownswing)
                    .accessibilityLabel("\(context.state.swingCount) swings")
            } compactTrailing: {
                if context.state.isPaused {
                    Image(systemName: "pause.fill").accessibilityLabel("Paused")
                } else {
                    Text(context.state.tempoText).monospacedDigit().accessibilityLabel(context.state.tempoSpoken)
                }
            } minimal: {
                Text("\(context.state.swingCount)")
                    .monospacedDigit()
                    .foregroundStyle(Palette.slateDownswing)
                    .accessibilityLabel("\(context.state.swingCount) swings")
            }
            .keylineTint(Palette.slateDownswing)
        }
    }
}

extension PracticeActivityAttributes.ContentState {
    var tempoText: String { tempoRatio.map { String(format: "%.1f:1", $0) } ?? "–" }
    var tempoSpoken: String { tempoRatio.map { String(format: "Tempo %.1f to 1", $0) } ?? "No tempo yet" }
}

private struct LockScreenView: View {
    let state: PracticeActivityAttributes.ContentState
    let isSimulated: Bool
    let isStale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(state.clubName).fontWeight(.semibold).foregroundStyle(Palette.onSlate)
                Spacer()
                StatusLine(state: state, isSimulated: isSimulated)
            }
            .font(.subheadline)
            HStack(alignment: .bottom) {
                Readout(label: "Swings", value: "\(state.swingCount)")
                Spacer()
                Readout(label: "Last tempo", value: state.tempoText)
                Spacer()
                if let path = state.path {
                    SlatePath(path: path).frame(height: 46)
                    Spacer()
                }
                VStack(alignment: .trailing, spacing: 0) {
                    Text("Time").font(.caption).foregroundStyle(Palette.onSlateSecondary)
                    ElapsedText(state: state).font(.system(.title2, design: .serif, weight: .semibold))
                }
            }
            if let ratio = state.tempoRatio { SlateTempoBar(ratio: ratio) }
            GoalLine(state: state)
            if isStale {
                Text("Open Swingwright to refresh.").font(.caption).foregroundStyle(Palette.slateCaution)
            }
        }
        .padding(16)
    }
}

private struct SlatePath: View {
    let path: PathSketch
    var body: some View {
        PathSketchView(path: path, backswing: Palette.slateBackswing, downswing: Palette.slateDownswing, lineWidth: 2.5)
    }
}

private struct GoalLine: View {
    let state: PracticeActivityAttributes.ContentState
    var body: some View {
        if let set = state.goalSet, let required = state.goalRequiredHits, let title = state.goalTitle {
            HStack(spacing: 8) {
                GoalMarks(set: set, hit: Palette.slateGood, miss: Palette.slateCaution, size: 9)
                Text(title).font(.caption).foregroundStyle(Palette.onSlateSecondary).lineLimit(1).minimumScaleFactor(0.8)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(title): \(set.count { $0 }) of \(set.count) swings hit, \(required) of \(GoalProgress.setSize) needed")
        }
    }
}

private struct SlateTempoBar: View {
    let ratio: Double
    var body: some View {
        TempoBar(backswing: ratio, downswing: 1, height: 8,
                 backswingColor: Palette.slateBackswing, downswingColor: Palette.slateDownswing)
    }
}

private struct Readout: View {
    let label: String
    let value: String
    var alignment: HorizontalAlignment = .leading
    var body: some View {
        VStack(alignment: alignment, spacing: 0) {
            Text(label).font(.caption).foregroundStyle(Palette.onSlateSecondary)
            Text(value)
                .font(.system(.title, design: .serif, weight: .semibold))
                .monospacedDigit()
                .contentTransition(.numericText())
                .foregroundStyle(Palette.onSlate)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct StatusLine: View {
    let state: PracticeActivityAttributes.ContentState
    let isSimulated: Bool
    var body: some View {
        if isSimulated {
            Label("Simulated", systemImage: "waveform.path").foregroundStyle(Palette.slateCaution)
        } else if state.isPaused {
            Label("Paused", systemImage: "pause.fill").foregroundStyle(Palette.slateCaution)
        } else if let onTarget = state.isOnTarget {
            Label(onTarget ? "On target" : "Off target", systemImage: onTarget ? "checkmark" : "arrow.left.and.right")
                .foregroundStyle(onTarget ? Palette.slateGood : Palette.slateCaution)
        } else {
            Label("Recording", systemImage: "record.circle").foregroundStyle(Palette.onSlateSecondary)
        }
    }
}

private struct ElapsedText: View {
    let state: PracticeActivityAttributes.ContentState
    var body: some View {
        Group {
            if state.isPaused {
                Text(Duration.seconds(state.elapsed).formatted(.time(pattern: .minuteSecond)))
            } else {
                Text(timerInterval: state.timerStart...Date.distantFuture, countsDown: false)
            }
        }
        .monospacedDigit()
        .multilineTextAlignment(.trailing)
        .foregroundStyle(Palette.onSlate)
        .frame(maxWidth: 90, alignment: .trailing)
    }
}
