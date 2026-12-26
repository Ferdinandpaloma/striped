import SwiftUI
import SwingAnalytics
import SwingCore
import SwingSession

/// Tries detector limits on a stored recording before using them. Nothing changes until the golfer saves.
struct DetectionTuningView: View {
    private enum Stage { case idle, working, done(DetectionComparison), failed(String) }
    @Environment(PracticeController.self) private var controller
    @Environment(SessionLibrary.self) private var library
    @State private var sessionID: UUID?
    @State private var sensitivity = 0.5
    @State private var tuning = DetectorTuning()
    @State private var stage = Stage.idle

    private var sessions: [SessionRecord] { library.sessions.filter { $0.endDate != nil && !$0.sources.isEmpty } }
    private var session: SessionRecord? { sessions.first { $0.id == sessionID } }
    private var draft: UserSettings {
        var settings = controller.settings
        settings.detectionSensitivity = sensitivity
        if let session { settings.detectorTuning[session.club.stroke.rawValue] = tuning.isDefault ? nil : tuning }
        return settings
    }

    var body: some View {
        SettingsForm {
            if sessions.isEmpty {
                Section { Text("Record a session first, with “Keep raw recordings” on in Settings.").foregroundStyle(Palette.inkSecondary) }
            } else {
                Section {
                    Picker("Session", selection: $sessionID) {
                        ForEach(sessions) { Text(title($0)).tag(Optional($0.id)) }
                    }
                } footer: {
                    if let session { Text("Changes below apply to every \(session.club.stroke.displayName) you make, not just this session.") }
                }
                if let session {
                    limits(for: session.club.stroke)
                    Section { runButton(session) }
                    if case .done(let comparison) = stage { results(comparison) }
                    Section {
                        Button("Save for future sessions") { controller.settings = draft }
                            .disabled(draft == controller.settings)
                        Button("Go back to built-in values", role: .destructive) { reset(session.club.stroke) }
                            .foregroundStyle(Palette.bad)
                            .disabled(tuning.isDefault && sensitivity == 0.5 && draft == controller.settings)
                    } footer: { Text("Built-in values come from generated swings, not real ones. Compare several sessions before you save.") }
                }
            }
        }
        .navigationTitle("Tune detection")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if sessionID == nil { sessionID = sessions.first?.id; load() } }
        .onChange(of: sessionID) { load() }
        .onChange(of: draft) { stage = .idle }
    }

    private func title(_ session: SessionRecord) -> String {
        session.startDate.formatted(.dateTime.month().day().hour().minute()) + ", \(session.club.displayName)" + (session.isSimulated ? " (simulated)" : "")
    }

    private func load() {
        stage = .idle
        sensitivity = controller.settings.detectionSensitivity
        tuning = session.flatMap { controller.settings.detectorTuning[$0.club.stroke.rawValue] } ?? DetectorTuning()
    }

    private func reset(_ stroke: StrokeType) {
        tuning = DetectorTuning()
        sensitivity = 0.5
        controller.settings = draft
    }

    // MARK: Limits

    @ViewBuilder private func limits(for stroke: StrokeType) -> some View {
        let builtIn = DetectorConfiguration(source: .watch, stroke: stroke, sensitivity: 0.5)
        Section {
            ValueSlider(title: "Sensitivity", value: $sensitivity, range: 0...1, step: 0.05, text: String(format: "%.2f", sensitivity))
        } footer: { Text("Higher accepts slower and shorter swings, for every club.") }
        Section {
            limit("Downswing speed needed", $tuning.peakRateScale, builtIn: 1, range: 0.4...2, format: "× %.2f")
            limit("Backswing turn needed", $tuning.backswingRotationScale, builtIn: 1, range: 0.4...2, format: "× %.2f")
            limit("Downswing faster than backswing by", $tuning.minimumPeakRatio, builtIn: builtIn.minimumPeakRatio, range: 1...2.5, format: "× %.2f")
            limit("Downswing in one plane", $tuning.minimumPlanarity, builtIn: builtIn.minimumPlanarity, range: 0.2...0.95, format: "at least %.2f")
            limit("Movement after the finish", $tuning.maximumSettleFraction, builtIn: builtIn.maximumSettleFraction, range: 0.1...1, format: "at most %.2f")
            limit("Movement at address", $tuning.maximumAddressRateFraction, builtIn: builtIn.maximumAddressRateFraction, range: 0.1...1.5, format: "at most %.2f")
        } header: { ListHeading("Limits") } footer: {
            Text("Turn on only what the rejections point to. Movement is a share of the swing’s own peak speed.")
        }
    }

    /// Off keeps the built-in value. `builtIn` is nil for a check that is normally not made.
    @ViewBuilder private func limit(_ title: String, _ value: Binding<Double?>, builtIn: Double?, range: ClosedRange<Double>, format: String) -> some View {
        Toggle(isOn: Binding(get: { value.wrappedValue != nil },
                             set: { value.wrappedValue = $0 ? min(range.upperBound, max(range.lowerBound, builtIn ?? 0.6)) : nil })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(builtIn.map { "Built in: " + String(format: format, $0) } ?? "Built in: not checked").font(.caption).foregroundStyle(Palette.inkSecondary)
            }
        }
        if let current = value.wrappedValue {
            ValueSlider(title: "Limit", value: Binding(get: { current }, set: { value.wrappedValue = $0 }), range: range, step: 0.05,
                        text: String(format: format, current))
        }
    }

    // MARK: Result

    @ViewBuilder private func runButton(_ session: SessionRecord) -> some View {
        switch stage {
        case .working: HStack { ProgressView(); Text("Searching the recording") }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(Palette.bad)
            Button("Try again") { run(session) }
        case .idle, .done: Button("Find swings with these values") { run(session) }
        }
    }

    private func run(_ session: SessionRecord) {
        let requested = draft
        stage = .working
        Task {
            let result: Stage
            do {
                let found = try await controller.previewDetection(sessionID: session.id, settings: requested)
                result = .done(DetectionComparison(stored: session, swings: found.swings, events: found.events))
            } catch { result = .failed(error.localizedDescription) }
            // Ignore a result for values that have since changed.
            if requested == draft, sessionID == session.id { stage = result }
        }
    }

    @ViewBuilder private func results(_ c: DetectionComparison) -> some View {
        Section {
            LabeledContent("Swings found", value: "\(c.found)")
            LabeledContent("Counted in the session", value: "\(c.stored)")
            LabeledContent("Newly found", value: "\(c.added.count)")
            LabeledContent("No longer found", value: "\(c.lost.count)")
            if c.missedFlags > 0 { LabeledContent("Missed swings you marked, now found", value: "\(c.missedFlagsFound) of \(c.missedFlags)") }
            if c.falseFlags > 0 { LabeledContent("Swings you removed, still found", value: "\(c.falseFlagsFound) of \(c.falseFlags)") }
        } header: { ListHeading("Compared with the session") }
        if !c.changes.isEmpty {
            Section(heading: "Different swings") {
                ForEach(c.changes) { change in LabeledContent(change.isAdded ? "Newly found" : "No longer found", value: change.time) }
            }
        }
        if !c.reasons.isEmpty {
            Section(heading: "Why movements were rejected") {
                ForEach(c.reasons, id: \.reason) { LabeledContent($0.reason, value: "\($0.count)") }
            }
        }
        if !c.rejections.isEmpty {
            Section { DisclosureGroup("All rejections (\(c.rejections.count))") { ForEach(c.rejections) { EventRow(line: $0) } } }
        }
    }
}

/// A trial detection next to what the session holds, including the golfer's own corrections.
struct DetectionComparison {
    struct Change: Identifiable { let id: UUID; let time: String; let isAdded: Bool }

    /// The same swing found twice has impact times this close.
    private static let sameSwing: TimeInterval = 0.5
    /// A missed swing is marked a little after it was made.
    private static let markingDelay: TimeInterval = 30

    let found: Int
    let stored: Int
    let added: [SwingRecord]
    let lost: [SwingRecord]
    let missedFlags: Int
    let missedFlagsFound: Int
    let falseFlags: Int
    let falseFlagsFound: Int
    let changes: [Change]
    let rejections: [EventLine]
    let reasons: [(reason: String, count: Int)]

    init(stored session: SessionRecord, swings: [SwingRecord], events: [DetectionEvent]) {
        func matches(_ swing: SwingRecord, _ time: TimeInterval) -> Bool { abs(swing.timeline.impact - time) < Self.sameSwing }
        let missed = (session.events ?? []).filter { $0.kind == .flaggedMissed }.map(\.time)
        let removed = session.removedImpacts
        let added = swings.filter { s in !session.swings.contains { matches($0, s.timeline.impact) } }
        let lost = session.swings.filter { s in !swings.contains { matches($0, s.timeline.impact) } }
        found = swings.count
        stored = session.swings.count
        self.added = added
        self.lost = lost
        falseFlags = removed.count
        falseFlagsFound = removed.count { time in swings.contains { matches($0, time) } }
        missedFlags = missed.count
        // Each found swing answers one mark at most.
        var candidates = added.map(\.timeline.impact).filter { t in !removed.contains { abs($0 - t) < Self.sameSwing } }
        missedFlagsFound = missed.sorted().count { mark in
            guard let i = candidates.lastIndex(where: { mark - $0 > -1 && mark - $0 < Self.markingDelay }) else { return false }
            candidates.remove(at: i)
            return true
        }
        let clock = SessionClock(session)
        changes = (added.map { ($0, true) } + lost.map { ($0, false) }).sorted { $0.0.timeline.impact < $1.0.timeline.impact }
            .map { Change(id: $0.id, time: clock.text(at: $0.timeline.impact), isAdded: $1) }
        let rejected = events.filter { $0.kind == .rejected }.sorted { $0.time < $1.time }
        rejections = rejected.map { EventLine($0, time: clock.text(at: $0.time)) }
        reasons = Dictionary(grouping: rejected) { $0.reason.map { DetectionCheck($0).title } ?? "Not stated" }.map { ($0.key, $0.value.count) }
            .sorted { ($1.count, $0.reason) < ($0.count, $1.reason) }
    }
}

extension StrokeType {
    fileprivate var displayName: String {
        switch self {
        case .full: "full swing"
        case .pitch: "pitch"
        case .chip: "chip"
        case .putt: "putt"
        }
    }
}

#if DEBUG
#Preview { PreviewHost { NavigationStack { DetectionTuningView() } } }
#endif
