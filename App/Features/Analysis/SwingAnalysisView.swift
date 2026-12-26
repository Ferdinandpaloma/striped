import SwiftUI
import SwingCore
import SwingSession

struct SwingAnalysisView: View {
    enum Loading { case loading, loaded(SwingMotion), failed(String) }

    let link: SwingLink
    @Environment(PracticeController.self) private var controller
    @Environment(SessionLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var loading = Loading.loading
    @State private var playhead = Playhead(time: LaunchOptions.has("-atTop") ? 0.7 : 0)
    @State private var confirmsRemoval = false
    @State private var usual: [MetricKind: UsualRange] = [:]
    @State private var editsLabel = false
    @State private var labelText = ""

    var body: some View {
        Group {
            if let swing = controller.swing(link, in: library) { content(swing) } else {
                ContentUnavailableView("Swing not found", systemImage: "figure.golf", description: Text("It may have been removed from this session."))
                    .background(Palette.canvas.ignoresSafeArea())
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { playhead.stop() }
    }

    private func content(_ swing: SwingRecord) -> some View {
        Page {
            if swing.isSimulated { SimulatedBanner(text: "Simulated swing. This is generated data, not your swing.") }
            hero(swing)
            if swing.club.stroke != .full { stroke(swing) }
            motion(swing)
            VStack(alignment: .leading, spacing: 12) {
                SectionHeading("Measurements", detail: "Tap a number to see what it means.")
                if !usual.isEmpty { UsualBandLegend(marker: "This swing") }
                ForEach(MetricGroup.allCases) { MetricGroupCard(group: $0, swing: swing, usual: usual) }
                QualityCard(quality: swing.quality, confidence: swing.confidence)
            }
        }
        .navigationTitle("Swing \(swing.index)")
        .toolbar { menu(swing) }
        .task(id: swing.timeline) { await load(swing) }
        .task(id: swing.club) { compareWithUsual(swing) }
        .alert("Label this swing", isPresented: $editsLabel) {
            TextField("7 iron, new grip", text: $labelText)
            Button("Save") { Task { await controller.setLabel(labelText, swing: swing) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Leave it empty to remove the label.") }
        .confirmationDialog("Remove this swing?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
            Button("Remove swing", role: .destructive) { Task { await controller.deleteSwing(swing); dismiss() } }
        } message: { Text("It will be taken out of this session and its averages.") }
    }

    private func load(_ swing: SwingRecord) async {
        do { loading = .loaded(try await SwingMotion.load(swing, store: controller.store, settings: controller.settings)) }
        catch is CancellationError {}
        catch { loading = .failed(error.localizedDescription) }
    }

    /// Against sessions of the same kind, leaving out the one this swing belongs to.
    private func compareWithUsual(_ swing: SwingRecord) {
        let others = library.sessions.filter { $0.id != swing.sessionID && $0.isSimulated == swing.isSimulated && $0.endDate != nil }
        let ranges = controller.usual(for: swing.club.stroke, in: ProgressScope.club(swing.club).sessions(in: others))
        usual = Dictionary(ranges.map { ($0.kind, $0) }) { first, _ in first }
    }

    private func editLabel(_ swing: SwingRecord) {
        labelText = swing.label ?? ""
        editsLabel = true
    }

    @ToolbarContentBuilder private func menu(_ swing: SwingRecord) -> some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                let others = (controller.record(link.sessionID, in: library)?.swings ?? []).filter { $0.id != swing.id }
                Menu("Compare with", systemImage: "square.split.2x1") {
                    ForEach(others.reversed()) { other in
                        NavigationLink(value: CompareLink(first: link, second: other.link)) {
                            Text("Swing \(other.index)" + (other.value(.tempoRatio).map { ", " + Format.ratio($0) } ?? ""))
                        }
                    }
                }
                .disabled(others.isEmpty)
                Button(swing.label == nil ? "Add a label" : "Edit label", systemImage: "tag") { editLabel(swing) }
                Button(swing.isPracticeSwing ? "Count this swing" : "Mark as practice swing",
                       systemImage: swing.isPracticeSwing ? "plus.circle" : "minus.circle") {
                    Task { await controller.setPracticeSwing(!swing.isPracticeSwing, swing: swing) }
                }
                Button("Not a swing", systemImage: "trash", role: .destructive) { confirmsRemoval = true }
            } label: { Label("Swing options", systemImage: "ellipsis.circle") }
        }
    }

    private func hero(_ swing: SwingRecord) -> some View {
        let target = controller.settings.targets(for: swing.club)
        let tempo = swing.metric(.tempoRatio)
        return VStack(alignment: .leading, spacing: 12) {
            Text("\(swing.club.displayName), \(swing.date.formatted(date: .abbreviated, time: .shortened))").foregroundStyle(Palette.inkSecondary)
            Text(tempo.map { Format.ratio($0.value) } ?? "No tempo")
                .font(.system(.largeTitle, design: .serif, weight: .semibold)).scaleEffect(1.5, anchor: .leading).padding(.vertical, 8)
                .monospacedDigit().foregroundStyle(Palette.ink)
                .accessibilityLabel(tempo.map { "Tempo \(Format.spokenRatio($0.value))" } ?? "No tempo")
            ViewThatFits(in: .horizontal) {
                HStack { chips(swing, tempo?.value, target) }
                VStack(alignment: .leading) { chips(swing, tempo?.value, target) }
            }
            Button { editLabel(swing) } label: {
                Label(swing.label ?? "Add a label", systemImage: "tag").font(.headline).frame(minHeight: 44)
            }
            .accessibilityLabel(swing.label.map { "Label: \($0)" } ?? "Add a label")
            .accessibilityHint("Edits the label")
        }
    }

    /// What matters most in a putt, chip or pitch: the path, how even it is, and its rhythm.
    private func stroke(_ swing: SwingRecord) -> some View {
        Card(spacing: 16) {
            Text("Stroke path").font(.cardHeading).accessibilityAddTraits(.isHeader)
            if let trace = trace(swing) {
                HandTraceView(trace: trace).frame(height: 150).frame(maxWidth: .infinity)
                    .background(Palette.inset, in: .rect(cornerRadius: 10))
                TempoLegend(backswing: "Back", downswing: "Through to est. impact")
                Text("Estimated shape of your hands from the front, enlarged to fit. It is not the path of the clubhead.")
                    .font(.caption).foregroundStyle(Palette.inkSecondary)
            } else {
                Text("There is no path for this swing. It needs clean motion from your watch or an arm sensor.").font(.subheadline).foregroundStyle(Palette.inkSecondary)
            }
            if let balance = swing.metric(.strokeBalance) {
                Divider().overlay(Palette.line)
                StrokeBalanceView(balance: balance)
            }
        }
    }

    private func trace(_ swing: SwingRecord) -> HandTrace? {
        if let path = swing.path { return HandTrace(path, handedness: controller.settings.handedness) }
        if case .loaded(let motion) = loading { return HandTrace(motion) }
        return nil
    }

    @ViewBuilder private func chips(_ swing: SwingRecord, _ tempo: Double?, _ target: SwingTargets) -> some View {
        if let tempo {
            let hit = target.contains(tempo: tempo)
            StatusChip(text: hit ? "On your \(Format.ratio(target.tempoRatio)) target" : "Target \(Format.ratio(target.tempoRatio))",
                       symbol: hit ? "checkmark" : tempo > target.tempoRatio ? "arrow.up" : "arrow.down", tone: hit ? .good : .caution)
        }
        if swing.isPracticeSwing { StatusChip(text: "Practice swing", symbol: "minus.circle") }
    }

    @ViewBuilder private func motion(_ swing: SwingRecord) -> some View {
        switch loading {
        case .loading:
            Card { ProgressView("Loading motion").frame(maxWidth: .infinity, minHeight: 160) }
        case .failed(let message):
            EmptyNote(title: "Motion could not be loaded", message: message, symbol: "exclamationmark.triangle")
        case .loaded(let motion) where motion.isEmpty:
            Card(spacing: 14) {
                Text("Phases").font(.cardHeading).accessibilityAddTraits(.isHeader)
                PhaseScrubber(timeline: swing.timeline, span: motion.span, playhead: playhead)
                PhaseList(timeline: swing.timeline, playhead: playhead)
            }
            EmptyNote(title: "No recording for this swing",
                      message: "Raw motion was not kept, so there are no charts. Turn on “Keep raw recordings” in Settings for future sessions.",
                      symbol: "waveform.slash")
        case .loaded(let motion):
            Card(spacing: 18) {
                Text("Motion").font(.cardHeading).accessibilityAddTraits(.isHeader)
                SwingFigure(motion: motion, playhead: playhead, handedness: controller.settings.handedness)
                PhaseScrubber(timeline: swing.timeline, span: motion.span, playhead: playhead)
                TempoLegend(downswing: "Downswing to est. impact")
                chart("Wrist rotation rate", "°/s", "Speed of rotation in any direction", motion.wrist, motion, .wrist, swing)
                chart("Head rotation", "°", "Turned from address, in any direction", motion.head, motion, .head, swing)
                chart("Hip turn", "°", "From address. Positive is away from the target", motion.hip, motion, .hip, swing)
            }
            Card {
                Text("Phases").font(.cardHeading).accessibilityAddTraits(.isHeader)
                PhaseList(timeline: swing.timeline, playhead: playhead)
            }
            SwingHalvesCard(swing: swing, motion: motion)
        }
    }

    @ViewBuilder private func chart(_ title: String, _ unit: String, _ note: String, _ points: [MotionPoint], _ motion: SwingMotion,
                                    _ group: MetricGroup, _ swing: SwingRecord) -> some View {
        if points.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.cardHeading)
                Text(group.missingExplanation(for: swing)).font(.subheadline).foregroundStyle(Palette.inkSecondary)
            }
        } else {
            MotionChart(title: title, unit: unit, note: note, points: points, motion: motion, playhead: playhead)
        }
    }
}

/// Backswing against downswing for the quantities that exist in both.
struct SwingHalvesCard: View {
    let swing: SwingRecord
    let motion: SwingMotion

    private struct Row: Identifiable { let id: String; let back: Double; let down: Double; let format: (Double) -> String }

    private var rows: [Row] {
        var rows: [Row] = []
        func add(_ name: String, _ back: Double?, _ down: Double?, _ format: @escaping (Double) -> String) {
            if let back, let down { rows.append(Row(id: name, back: abs(back), down: abs(down), format: format)) }
        }
        let top = motion.relative(.top), impact = motion.relative(.impact)
        add("Time", swing.value(.backswingDuration), swing.value(.downswingDuration), Format.seconds)
        if top > 0, impact > top {
            add("Fastest wrist rotation", motion.wrist.peak(in: 0...top), motion.wrist.peak(in: top...impact)) { String(format: "%.0f°/s", $0) }
        }
        add("Forearm rotation", swing.value(.wristRotationBackswing), swing.value(.wristRotationDownswing)) { String(format: "%.0f°", $0) }
        add("Hip turn", swing.value(.hipTurnBackswing), swing.value(.hipTurnDownswing)) { String(format: "%.0f°", $0) }
        return rows
    }

    var body: some View {
        if !rows.isEmpty {
            Card(spacing: 16) {
                Text("Backswing and downswing").font(.cardHeading).accessibilityAddTraits(.isHeader)
                TempoLegend()
                ForEach(rows) { row in
                    let peak = max(row.back, row.down, 0.001)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(row.id).font(.subheadline.weight(.medium)).foregroundStyle(Palette.ink)
                        bar(row.back / peak, row.format(row.back), Palette.backswing)
                        bar(row.down / peak, row.format(row.down), Palette.downswing)
                    }
                    .accessibilityElement()
                    .accessibilityLabel(row.id)
                    .accessibilityValue("Backswing \(row.format(row.back)), downswing \(row.format(row.down))")
                }
            }
        }
    }

    private func bar(_ fraction: Double, _ text: String, _ color: Color) -> some View {
        HStack(spacing: 8) {
            GeometryReader { proxy in
                UnevenRoundedRectangle(bottomTrailingRadius: 4, topTrailingRadius: 4).fill(color)
                    .frame(width: max(2, proxy.size.width * fraction))
            }
            .frame(height: 12)
            Text(text).font(.subheadline).monospacedDigit().foregroundStyle(Palette.inkSecondary)
                .frame(minWidth: 76, alignment: .trailing).fixedSize()
        }
    }
}

#if DEBUG
private struct LatestSwingPreview: View {
    @Environment(SessionLibrary.self) private var library
    var body: some View {
        NavigationStack { if let link = library.sessions.first?.swings.last?.link { SwingAnalysisView(link: link).appDestinations() } }
    }
}
#Preview { PreviewHost { LatestSwingPreview() } }
#endif
