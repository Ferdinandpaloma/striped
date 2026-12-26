import SwiftUI
import SwingCore

struct LiveView: View {
    let controller: WatchController
    @State private var page = 0

    var body: some View {
        // The Crown or a swipe reaches the controls, so nothing on the first page can be tapped by accident.
        NavigationStack {
            TabView(selection: $page) {
                SwingGlanceView(controller: controller).tag(0)
                ControlsView(controller: controller) { page = 0 }.tag(1)
            }
            .tabViewStyle(.verticalPage)
            // Beside the clock, which leaves the small watches enough height for the results.
            .toolbar { ToolbarItem(placement: .topBarLeading) { RecordingTimer(controller: controller) } }
        }
    }
}

/// Same meaning as on the iPhone: backswing blue, downswing persimmon.
enum WatchPalette {
    static let backswing = Color(red: 0x5B / 255, green: 0xA0 / 255, blue: 0xE6 / 255)
    static let downswing = Color(red: 0xF2 / 255, green: 0x7A / 255, blue: 0x4E / 255)
}

private struct RecordingTimer: View {
    let controller: WatchController
    @Environment(\.isLuminanceReduced) private var isDimmed

    var body: some View {
        let isPaused = controller.phase == .paused
        HStack(spacing: 4) {
            Image(systemName: isPaused ? "pause.fill" : "record.circle")
                .foregroundStyle(isPaused ? .yellow : .red)
                .opacity(isDimmed ? 0.6 : 1)
            // Always On updates once a minute at most, so seconds would be stale there.
            TimelineView(.periodic(from: .now, by: isDimmed ? 60 : 1)) { context in
                let elapsed = controller.timer.elapsed(at: context.date)
                Text(isDimmed ? "\(Int(elapsed) / 60) min"
                              : Duration.seconds(elapsed.rounded(.down)).formatted(.time(pattern: elapsed >= 3600 ? .hourMinuteSecond : .minuteSecond)))
                    .monospacedDigit()
            }
        }
        .font(.footnote.weight(.semibold))
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isPaused ? "Paused" : "Recording")
    }
}

/// Readable at arm's length: tempo and its verdict, swing count, hand path and goal.
private struct SwingGlanceView: View {
    let controller: WatchController
    @Environment(\.isLuminanceReduced) private var isDimmed

    private var isPaused: Bool { controller.phase == .paused }
    private var tally: SwingTally { controller.tally }

    var body: some View {
        VStack(spacing: 2) {
            Spacer(minLength: 0)
            // Drops the drawing first, then the goal, when text is large or the watch is small.
            ViewThatFits(in: .vertical) {
                results(showsPath: true, showsGoal: true)
                results(showsPath: false, showsGoal: true)
                results(showsPath: false, showsGoal: false)
            }
            .layoutPriority(1) // otherwise it is offered no more than each spacer gets
            Spacer(minLength: 0)
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 4)
    }

    private func results(showsPath: Bool, showsGoal: Bool) -> some View {
        VStack(spacing: 4) {
            if let ratio = tally.tempo {
                tempo(ratio)
                HStack(spacing: 10) {
                    count(size: 30)
                    if showsPath, !isDimmed, let path = tally.path {
                        PathSketchView(path: path, backswing: WatchPalette.backswing, downswing: WatchPalette.downswing)
                            .frame(height: 44)
                    }
                }
            } else {
                count(size: 64)
                Text(isPaused ? "Paused" : tally.count == 0 ? "Swing when ready" : "No tempo for this swing")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            if showsGoal, let goal = tally.goal { GoalDots(goal: goal, isDimmed: isDimmed) }
        }
    }

    private func count(size: CGFloat) -> some View {
        VStack(spacing: -4) {
            Text(tally.count, format: .number)
                .font(.system(size: size, weight: .bold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
            Text(tally.count == 1 ? "swing" : "swings").font(.footnote).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tally.count == 1 ? "1 swing" : "\(tally.count) swings")
    }

    private func tempo(_ ratio: Double) -> some View {
        HStack(spacing: 6) {
            Text(MetricKind.tempoRatio.formatted(ratio))
                .font(.system(.title, design: .rounded).bold())
                .monospacedDigit()
            if let onTarget = tally.isOnTarget {
                Image(systemName: onTarget ? "checkmark.circle.fill" : targetSymbol(ratio))
                    .font(.title3)
                    .foregroundStyle(onTarget ? .green : .orange)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .opacity(isDimmed ? 0.8 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Latest tempo \(String(format: "%.1f", ratio)) to 1")
        .accessibilityValue(tally.isOnTarget.map { $0 ? "On target" : "Off target" } ?? "")
    }

    /// Points the way the ratio has to go.
    private func targetSymbol(_ ratio: Double) -> String {
        ratio > (controller.config?.targets.tempoRatio ?? ratio) ? "arrow.down.circle.fill" : "arrow.up.circle.fill"
    }

    @ViewBuilder private var footer: some View {
        Group {
            if controller.isSimulatedSession {
                Label("Simulated", systemImage: "waveform.path").foregroundStyle(.purple)
            } else if let notice = controller.notice {
                Label(notice.title, systemImage: notice.symbol).foregroundStyle(notice.isProblem ? .orange : .secondary)
            } else {
                Text(controller.club.displayName).foregroundStyle(.secondary)
            }
        }
        .font(.footnote)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }
}

/// One mark per swing of the current set of ten.
private struct GoalDots: View {
    let goal: GoalProgress
    let isDimmed: Bool

    var body: some View {
        Group {
            if goal.isComplete {
                Label("Goal complete", systemImage: "flag.checkered").font(.footnote)
            } else {
                GoalMarks(set: goal.currentSet, hit: .green, miss: .orange)
            }
        }
        .opacity(isDimmed ? 0.5 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(goal.goal.kind.title)
        .accessibilityValue(goal.isComplete ? "Complete"
            : "Level \(goal.level), \(goal.hits) of \(goal.currentSet.count) swings hit, \(goal.requiredHits) of \(GoalProgress.setSize) needed")
    }
}

private struct ControlsView: View {
    let controller: WatchController
    let onDone: () -> Void
    @State private var confirmsEnd = false

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Button { controller.togglePause() } label: {
                    Label(controller.phase == .paused ? "Resume" : "Pause",
                          systemImage: controller.phase == .paused ? "play.fill" : "pause.fill")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .tint(.yellow)
                Button {
                    controller.markMissedSwing()
                    onDone()
                } label: {
                    Label("Missed a swing", systemImage: "flag").frame(maxWidth: .infinity, minHeight: 44)
                }
                .disabled(controller.phase != .recording)
                .accessibilityHint("Marks a swing that was not counted")
                Button(role: .destructive) { confirmsEnd = true } label: {
                    Label("End session", systemImage: "stop.fill").frame(maxWidth: .infinity, minHeight: 44)
                }
                .tint(.red)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Press the Digital Crown and side button together to pause without looking.")
                        .foregroundStyle(.secondary)
                    LinkStatusView(controller: controller)
                    if let goal = controller.config?.goalTitle { Label(goal, systemImage: "flag") }
                    if let rate = controller.sampleRate {
                        Label("\(rate, format: .number.precision(.fractionLength(0))) Hz", systemImage: "waveform")
                    }
                }
                .font(.footnote)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .confirmationDialog("End this session?", isPresented: $confirmsEnd) {
            Button("End session", role: .destructive) { controller.stop() }
            Button("Keep recording", role: .cancel) {}
        }
    }
}
