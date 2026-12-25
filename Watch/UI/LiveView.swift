import SwiftUI
import SwingCore

struct LiveView: View {
    let controller: WatchController
    @State private var page = 0

    var body: some View {
        TabView(selection: $page) {
            SwingGlanceView(controller: controller).tag(0)
            ControlsView(controller: controller).tag(1)
        }
        .tabViewStyle(.verticalPage)
    }
}

/// Readable at arm's length: swing count, latest tempo, recording state.
private struct SwingGlanceView: View {
    let controller: WatchController
    @Environment(\.isLuminanceReduced) private var isDimmed

    private var isPaused: Bool { controller.phase == .paused }

    var body: some View {
        VStack(spacing: 2) {
            header
            Spacer(minLength: 0)
            Text(controller.tally.count, format: .number)
                .font(.system(size: 68, weight: .bold, design: .rounded))
                .monospacedDigit()
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .contentTransition(.numericText())
                .accessibilityLabel("\(controller.tally.count) swings")
            Text(controller.tally.count == 1 ? "swing" : "swings")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Spacer(minLength: 0)
            tempo
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 4)
    }

    private var header: some View {
        HStack(spacing: 6) {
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
            Spacer(minLength: 0)
        }
        .font(.headline)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isPaused ? "Paused" : "Recording")
    }

    @ViewBuilder private var tempo: some View {
        if let ratio = controller.tally.tempo {
            HStack(spacing: 6) {
                Text(MetricKind.tempoRatio.formatted(ratio))
                    .font(.title2.bold())
                    .monospacedDigit()
                if let onTarget = controller.tally.isOnTarget {
                    Image(systemName: onTarget ? "checkmark.circle.fill" : targetSymbol(ratio))
                        .font(.title3)
                        .foregroundStyle(onTarget ? .green : .orange)
                }
            }
            .opacity(isDimmed ? 0.8 : 1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Latest tempo \(String(format: "%.1f", ratio)) to 1")
            .accessibilityValue(controller.tally.isOnTarget.map { $0 ? "On target" : "Off target" } ?? "")
        } else {
            Text(isPaused ? "Paused" : "Swing when ready")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func targetSymbol(_ ratio: Double) -> String {
        ratio > (controller.config?.targets.tempoRatio ?? ratio) ? "arrow.down.circle.fill" : "arrow.up.circle.fill"
    }

    @ViewBuilder private var footer: some View {
        if controller.isSimulatedSession {
            Label("Simulated", systemImage: "waveform.path").font(.footnote).foregroundStyle(.purple)
        } else if controller.recordsOnlyWhileAwake {
            Label("May stop when wrist drops", systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(.orange)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        } else {
            HStack(spacing: 8) {
                Image(systemName: controller.isPhoneReachable ? "iphone" : "iphone.slash")
                    .accessibilityLabel(controller.isPhoneReachable ? "iPhone connected" : "iPhone not connected")
                if controller.pendingCount > 2 {
                    Image(systemName: "arrow.triangle.2.circlepath").accessibilityLabel("Waiting to sync")
                }
                Text(controller.club.displayName)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }
}

private struct ControlsView: View {
    let controller: WatchController

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Button { controller.togglePause() } label: {
                    Label(controller.phase == .paused ? "Resume" : "Pause",
                          systemImage: controller.phase == .paused ? "play.fill" : "pause.fill")
                        .frame(maxWidth: .infinity, minHeight: 40)
                }
                .tint(.yellow)
                Button(role: .destructive) { controller.stop() } label: {
                    Label("End session", systemImage: "stop.fill").frame(maxWidth: .infinity, minHeight: 40)
                }
                .tint(.red)
                VStack(alignment: .leading, spacing: 4) {
                    LinkStatusView(controller: controller)
                    if let rate = controller.sampleRate {
                        Label("\(rate, format: .number.precision(.fractionLength(0))) Hz", systemImage: "waveform")
                    }
                    if controller.recordsOnlyWhileAwake {
                        Text("Without a workout, recording may stop when your wrist drops. Allow workouts for Swingwright in the Health settings.")
                            .foregroundStyle(.orange)
                    }
                }
                .font(.footnote)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
