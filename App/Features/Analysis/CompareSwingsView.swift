import Charts
import SwiftUI
import SwingCore
import SwingSession

struct CompareSwingsView: View {
    let link: CompareLink
    @Environment(PracticeController.self) private var controller
    @Environment(SessionLibrary.self) private var library
    @State private var second: SwingLink?
    @State private var motions: (SwingMotion, SwingMotion)?
    @State private var loadError: String?

    var body: some View {
        if let a = controller.swing(link.first, in: library), let b = controller.swing(second ?? link.second, in: library) {
            content(a, b)
        } else {
            ContentUnavailableView("Swings not found", systemImage: "square.split.2x1", description: Text("One of them may have been removed."))
                .background(Palette.canvas.ignoresSafeArea())
        }
    }

    private func content(_ a: SwingRecord, _ b: SwingRecord) -> some View {
        Page(spacing: 20) {
            if a.isSimulated || b.isSimulated { SimulatedBanner(text: "At least one of these swings is simulated.") }
            Card(spacing: 16) {
                tempo(a, name: "Swing \(a.index)", marker: Palette.ink)
                Divider().overlay(Palette.line)
                tempo(b, name: "Swing \(b.index)", marker: Palette.comparison)
                TempoLegend()
            }
            if let motions {
                overlay("Wrist rotation rate, °/s", motions.0.wrist, motions.1.wrist, a, b)
                overlay("Head rotation, °", motions.0.head, motions.1.head, a, b)
                overlay("Hip turn, °", motions.0.hip, motions.1.hip, a, b)
            } else if let loadError {
                EmptyNote(title: "Motion could not be loaded", message: loadError, symbol: "exclamationmark.triangle")
            } else {
                ProgressView("Loading motion").frame(maxWidth: .infinity, minHeight: 120)
            }
            table(a, b)
        }
        .navigationTitle("Compare swings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Change swing") {
                    ForEach((controller.record(b.sessionID, in: library)?.swings ?? []).filter { $0.id != a.id && $0.id != b.id }) { swing in
                        Button("Swing \(swing.index)") { second = swing.link }
                    }
                }
            }
        }
        .task(id: b.id) {
            do {
                async let first = SwingMotion.load(a, store: controller.store, settings: controller.settings)
                async let other = SwingMotion.load(b, store: controller.store, settings: controller.settings)
                motions = try await (first, other)
            } catch is CancellationError {} catch { loadError = error.localizedDescription }
        }
    }

    private func tempo(_ swing: SwingRecord, name: String, marker: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                LegendItem(color: marker, text: "\(name), \(swing.club.displayName)")
                Spacer()
                Text(swing.value(.tempoRatio).map(Format.ratio) ?? "No tempo").font(.figure).monospacedDigit()
            }
            GeometryReader { proxy in
                // Both bars share one time scale.
                TempoBar(backswing: swing.timeline.backswingDuration, downswing: swing.timeline.downswingDuration, height: 12)
                    .frame(width: proxy.size.width * min(1, swing.timeline.swingDuration / longest))
            }
            .frame(height: 12)
        }
        .accessibilityElement(children: .combine)
    }

    private var longest: Double {
        [link.first, second ?? link.second].compactMap { controller.swing($0, in: library)?.timeline.swingDuration }.max().map { max($0, 0.01) } ?? 1
    }

    @ViewBuilder private func overlay(_ title: String, _ a: [MotionPoint], _ b: [MotionPoint], _ first: SwingRecord, _ other: SwingRecord) -> some View {
        Card {
            Text(title).font(.cardHeading)
            if a.isEmpty || b.isEmpty {
                Text("Both swings need this sensor. \(a.isEmpty ? "Swing \(first.index)" : "Swing \(other.index)") has no data for it.")
                    .font(.subheadline).foregroundStyle(Palette.inkSecondary)
            } else {
                HStack(spacing: 16) {
                    LegendItem(color: Palette.ink, text: "Swing \(first.index)")
                    LegendItem(color: Palette.comparison, text: "Swing \(other.index), dashed")
                }
                .font(.caption).foregroundStyle(Palette.inkSecondary)
                Chart {
                    ForEach(a) { LineMark(x: .value("Seconds from takeaway", $0.time), y: .value(title, $0.value), series: .value("Swing", "Swing \(first.index)")) }
                        .foregroundStyle(Palette.ink).lineStyle(StrokeStyle(lineWidth: 2))
                    ForEach(b) { LineMark(x: .value("Seconds from takeaway", $0.time), y: .value(title, $0.value), series: .value("Swing", "Swing \(other.index) ")) }
                        .foregroundStyle(Palette.comparison).lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 3]))
                }
                .motionAxes()
                .frame(height: 150)
                .accessibilityLabel("\(title), both swings lined up at takeaway")
            }
        }
    }

    private func table(_ a: SwingRecord, _ b: SwingRecord) -> some View {
        let shared = MetricKind.allCases.filter { a.metric($0) != nil && b.metric($0) != nil }
        return Card(spacing: 12) {
            Text("Measurements in both swings").font(.cardHeading)
            if shared.isEmpty { Text("These swings have no measurements in common.").foregroundStyle(Palette.inkSecondary) }
            ForEach(shared) { kind in
                let x = a.value(kind)!, y = b.value(kind)!
                VStack(alignment: .leading, spacing: 4) {
                    Text(kind.displayName).font(.subheadline).foregroundStyle(Palette.inkSecondary)
                    HStack {
                        LegendItem(color: Palette.ink, text: kind.formatted(x)).frame(maxWidth: .infinity, alignment: .leading)
                        LegendItem(color: Palette.comparison, text: kind.formatted(y)).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.headline).monospacedDigit().foregroundStyle(Palette.ink)
                }
                .accessibilityElement()
                .accessibilityLabel(kind.displayName)
                .accessibilityValue("Swing \(a.index) \(kind.formatted(x)), swing \(b.index) \(kind.formatted(y))")
                if kind != shared.last { Divider().overlay(Palette.line) }
            }
        }
    }
}
