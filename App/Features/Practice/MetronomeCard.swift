import SwiftUI
import SwingAudio
import SwingCore
import SwingSession

/// A named metronome setting. Full swings use 3:1 and short strokes 2:1.
struct MetronomePace: Hashable, Identifiable {
    let name: String
    let ratio: Double
    /// Takeaway to impact, seconds.
    let swingDuration: Double
    var id: String { name }

    static func all(for stroke: StrokeType) -> [MetronomePace] {
        stroke == .full
            ? [.init(name: "Brisk", ratio: 3, swingDuration: 0.95), .init(name: "Steady", ratio: 3, swingDuration: 1.1),
               .init(name: "Smooth", ratio: 3, swingDuration: 1.25), .init(name: "Easy", ratio: 3, swingDuration: 1.4)]
            : [.init(name: "Brisk", ratio: 2, swingDuration: 0.75), .init(name: "Steady", ratio: 2, swingDuration: 0.9),
               .init(name: "Smooth", ratio: 2, swingDuration: 1.05)]
    }
}

extension MetronomeSettings {
    func pace(for stroke: StrokeType) -> MetronomePace? {
        MetronomePace.all(for: stroke).first { abs($0.ratio - ratio) < 0.01 && abs($0.swingDuration - swingDuration) < 0.001 }
    }

    mutating func apply(_ pace: MetronomePace) { ratio = pace.ratio; swingDuration = pace.swingDuration }

    /// Swaps between the full-swing and short-stroke paces, remembering the golfer's own choice for each.
    mutating func follow(_ stroke: StrokeType) {
        let memory = UserDefaults.standard
        let current = memory.string(forKey: Self.kindKey) ?? "full", new = stroke == .full ? "full" : "short"
        guard current != new else { return }
        memory.set([ratio, swingDuration], forKey: "metronome." + current)
        memory.set(new, forKey: Self.kindKey)
        if let saved = memory.array(forKey: "metronome." + new) as? [Double], saved.count == 2 {
            ratio = saved[0]; swingDuration = saved[1]
        } else { apply(MetronomePace.all(for: stroke)[1]) }
    }

    /// For when settings go back to their defaults, which are for full swings.
    static func forgetPaces() {
        for key in [kindKey, "metronome.full", "metronome.short"] { UserDefaults.standard.removeObject(forKey: key) }
    }

    private static let kindKey = "metronome.kind"
}

struct MetronomeCard: View {
    @Environment(PracticeController.self) private var controller
    @Environment(Metronome.self) private var metronome
    @Environment(Router.self) private var router
    @State private var isExpanded = false

    var body: some View {
        @Bindable var controller = controller
        let settings = controller.settings.metronome
        let stroke = router.club.stroke
        Card(spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Metronome").font(.cardHeading).accessibilityAddTraits(.isHeader)
                    Text("\(Format.ratio(settings.ratio)) in \(Format.seconds(settings.swingDuration)), for \(stroke.displayName.lowercased())")
                        .font(.subheadline).monospacedDigit().foregroundStyle(Palette.inkSecondary)
                }
                Spacer()
                Button { toggle() } label: {
                    Image(systemName: metronome.isRunning ? "stop.fill" : "play.fill").font(.title3)
                        .foregroundStyle(Palette.onPersimmon).frame(width: 52, height: 52)
                        .background(Palette.persimmon, in: .circle)
                }
                .accessibilityLabel(metronome.isRunning ? "Stop metronome" : "Start metronome")
            }
            HStack(spacing: 8) {
                beat("Takeaway", .takeaway); beat("Top", .top); beat("Impact", .impact)
            }
            .accessibilityHidden(true)
            ChipPicker("Pace", selection: Binding(get: { settings.pace(for: stroke) }, set: { pace in
                if let pace { controller.settings.metronome.apply(pace) }
            }), options: MetronomePace.all(for: stroke).map { ($0, $0.name) }, chip: Palette.inset)
                .clipShape(.rect(cornerRadius: 10))
            DisclosureGroup("Adjust", isExpanded: $isExpanded) { MetronomeControls(settings: $controller.settings.metronome).padding(.top, 8) }
                .font(.headline)
        }
    }

    private func toggle() {
        if metronome.isRunning { metronome.stop() } else {
            metronome.start(controller.settings.metronome, volume: controller.settings.audio.volume)
        }
    }

    private func beat(_ name: String, _ beat: Metronome.Beat) -> some View {
        let isOn = metronome.isRunning && metronome.lastBeat == beat
        return Text(name).font(.caption).lineLimit(1).minimumScaleFactor(0.7)
            .foregroundStyle(isOn ? Palette.card : Palette.inkSecondary)
            .frame(maxWidth: .infinity).padding(.vertical, 6)
            .background(isOn ? Palette.ink : Palette.inset, in: .rect(cornerRadius: 6))
    }
}

private struct MetronomeControls: View {
    @Binding var settings: MetronomeSettings
    var body: some View {
        VStack(spacing: 14) {
            ValueSlider(title: "Ratio", value: $settings.ratio, range: 1.5...4, step: 0.1, text: Format.ratio(settings.ratio))
            ValueSlider(title: "Takeaway to impact", value: $settings.swingDuration, range: 0.6...2, step: 0.05, text: Format.seconds(settings.swingDuration))
            ValueSlider(title: "Rest between swings", value: $settings.restDuration, range: 0.5...8, step: 0.5, text: String(format: "%.1f s", settings.restDuration))
            Picker("Sound", selection: $settings.sound) {
                Text("Tones").tag(MetronomeSound.tones)
                Text("Wood block").tag(MetronomeSound.wood)
            }
            .pickerStyle(.segmented)
            Toggle("Haptic beats", isOn: $settings.hapticsEnabled)
        }
        .font(.body)
    }
}

struct ValueSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack { Text(title); Spacer(); Text(text).monospacedDigit().foregroundStyle(Palette.inkSecondary) }
                .accessibilityHidden(true)
            Slider(value: $value, in: range, step: step).accessibilityLabel(title).accessibilityValue(text)
        }
    }
}
