import Foundation
import OSLog
import SwingCore
import SwingSession
import UIKit

/// Everything the diagnostics screen shows, captured at one moment. The screen and the text report use the same rows.
struct DiagnosticsReport {
    struct Sensor: Identifiable {
        let source: SensorSource
        let state: ConnectionState
        let isSimulated: Bool
        /// Could name the golfer ("Ada's AirPods"), so it is shown but kept out of the text report.
        let name: String?
        let rows: [DiagnosticItem]
        /// What the source itself reports.
        let details: [DiagnosticItem]
        var id: SensorSource { source }
    }

    let date: Date
    let recording: [DiagnosticItem]
    let sensors: [Sensor]
    /// Newest first.
    let events: [EventLine]
    let isSimulated: Bool

    @MainActor
    init(_ controller: PracticeController, details: [SensorSource: [DiagnosticItem]]) {
        let now = Date(), uptime = ProcessInfo.processInfo.systemUptime
        date = now
        isSimulated = controller.settings.useSimulatedSensors
        let session = controller.session
        recording = [
            DiagnosticItem("State", Self.name(of: controller.state)),
            DiagnosticItem("Active time", Format.clock(controller.elapsed(at: now))),
            DiagnosticItem("Swings", "\(controller.swings.count)"),
            DiagnosticItem("Phase", controller.currentPhase?.displayName ?? "None"),
            DiagnosticItem("Club", session?.club.displayName ?? "None"),
            DiagnosticItem("Raw recording", controller.settings.keepRawRecordings ? "On" : "Off"),
        ]
        sensors = SensorSource.allCases.compactMap { source in
            let status = controller.devices[source], stream = controller.diagnostics[source]
            guard status != nil || stream != nil else { return nil }
            return Sensor(source: source, state: status?.state ?? .disconnected, isSimulated: status?.isSimulated ?? false, name: status?.name,
                          rows: Self.rows(status, stream, controller.calibrations[source], now: now, uptime: uptime),
                          details: details[source] ?? [])
        }
        events = EventLine.lines(for: session, limit: 100)
    }

    private static func rows(_ status: DeviceStatus?, _ stream: StreamDiagnostics?, _ calibration: SensorCalibration?,
                             now: Date, uptime: TimeInterval) -> [DiagnosticItem] {
        var rows: [DiagnosticItem] = []
        func add(_ label: String, _ value: String?) { if let value { rows.append(DiagnosticItem(label, value)) } }
        add("Status", status?.detail)
        add("Battery", status?.batteryLevel.map { Format.percent($0 * 100) })
        if let stream {
            add("Sample rate", stream.sampleRate.map { String(format: "%.1f Hz", $0) } ?? "Not known yet")
            add("Samples", "\(stream.sampleCount) in \(stream.batchCount) batches")
            add("Last sample", stream.lastSampleTime.map { String(format: "%.1f s ago", uptime - $0) })
            add("Latency", stream.latency.map(milliseconds))
            add("Missing samples", "\(stream.missingSamples)")
            add("Out of order", "\(stream.outOfOrderSamples)")
            add("Largest gap", milliseconds(stream.largestGap))
            add("Clock offset", stream.clockOffset.map { String(format: "%.3f s", $0.offset) })
            add("Clock uncertainty", stream.clockOffset.map { milliseconds($0.uncertainty) })
        } else { add("Samples", "None received") }
        if let calibration {
            add("Calibrated", calibration.date.formatted(.relative(presentation: .numeric)))
            add("Calibration quality", Format.percent(calibration.quality * 100))
            add("Movement while calibrating", String(format: "%.3f rad/s", calibration.stillness))
        } else { add("Calibrated", "No") }
        return rows
    }

    private static func milliseconds(_ seconds: TimeInterval) -> String { String(format: "%.0f ms", seconds * 1000) }

    private static func name(of state: PracticeController.State) -> String {
        switch state {
        case .idle: "Not recording"
        case .starting: "Starting"
        case .recording: "Recording"
        case .paused: "Paused"
        case .stopping: "Stopping"
        case .calibrating(let source): "Calibrating \(source.displayName)"
        }
    }

    // MARK: Text

    /// For sending to a developer. Leaves out device names, notes and swing labels.
    func text(settings: UserSettings, errors: [String]) -> String {
        var lines = ["Swingwright diagnostics, \(date.formatted(.iso8601))",
                     "App \(Self.version), iOS \(ProcessInfo.processInfo.operatingSystemVersionString), \(Self.model)"]
        if isSimulated { lines.append("SIMULATED SENSORS") }
        lines.append(String(format: "Sensitivity %.2f", settings.detectionSensitivity)
            + ", \(settings.handedness.rawValue)-handed, watch \(settings.watchWrist.rawValue) wrist, crown \(settings.watchCrown.rawValue), iPhone \(settings.phonePlacement.rawValue)")
        for (stroke, tuning) in settings.detectorTuning.sorted(by: { $0.key < $1.key }) {
            lines.append("Tuning \(stroke): " + tuning.changes.map { "\($0.name) \(String(format: "%.2f", $0.value))" }.joined(separator: ", "))
        }
        lines += section("Recording", recording)
        for sensor in sensors { lines += section("\(sensor.source.displayName): \(sensor.state.displayName)", sensor.rows + sensor.details) }
        lines += ["", "Recent errors"] + (errors.isEmpty ? ["None"] : errors)
        lines += ["", "Detection events, newest first"] + (events.isEmpty ? ["None"] : events.map { "\($0.time)  \($0.title)  \($0.detail)" })
        var text = lines.joined(separator: "\n")
        for sensor in sensors {
            if let name = sensor.name, name != sensor.source.displayName, !name.isEmpty { text = text.replacingOccurrences(of: name, with: "[device name]") }
        }
        return text
    }

    private func section(_ title: String, _ items: [DiagnosticItem]) -> [String] {
        ["", title] + items.filter { !$0.label.localizedCaseInsensitiveContains("name") }.map { "  \($0.label): \($0.value)" }
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }

    /// Model identifier such as "iPhone18,1".
    private static var model: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// Errors this app logged since it was launched, newest first.
    static func loggedErrors() async -> [String] {
        await Task.detached(priority: .utility) {
            guard let store = try? OSLogStore(scope: .currentProcessIdentifier),
                  let entries = try? store.getEntries(matching: NSPredicate(format: "subsystem == %@", "com.ferdinandpaloma.swingwright")) else { return [] }
            return entries.compactMap { $0 as? OSLogEntryLog }.filter { $0.level == .error || $0.level == .fault }.suffix(20).reversed()
                .map { "\($0.date.formatted(date: .omitted, time: .standard)) \($0.category): \($0.composedMessage)" }
        }.value
    }
}

/// One detection event, ready to show.
struct EventLine: Identifiable {
    let id: UUID
    let kind: DetectionEvent.Kind
    let time: String
    let title: String
    let detail: String

    init(_ event: DetectionEvent, time: String) {
        id = event.id
        kind = event.kind
        self.time = time
        title = switch event.kind {
        case .detected: "Swing"
        case .rejected: "Rejected"
        case .flaggedMissed: "You marked a missed swing"
        case .flaggedFalse: "You removed this swing"
        }
        let check = event.reason.map(DetectionCheck.init)
        var parts = [event.source?.displayName, check?.title].compactMap { $0 }
        if let value = event.value {
            if let check {
                parts.append(check.text(value) + (event.limit.map { ", needs \(value < $0 ? "at least" : "at most") \(check.text($0))" } ?? ""))
            } else { parts.append("confidence " + Format.percent(value * 100)) }
        }
        detail = parts.joined(separator: ", ")
    }

    static func lines(for session: SessionRecord?, limit: Int) -> [EventLine] {
        guard let session else { return [] }
        let clock = SessionClock(session)
        return (session.events ?? []).sorted { $0.time > $1.time }.prefix(limit).map { EventLine($0, time: clock.text(at: $0.time)) }
    }
}

/// A detector check in the words of the tuning screen, with values in familiar units.
struct DetectionCheck {
    private enum Unit { case degreesPerSecond, degrees, seconds, gravity, ratio, share }
    let title: String
    private let unit: Unit

    init(_ reason: String) {
        (title, unit) = switch reason {
        case "peakRate": ("Downswing too slow", .degreesPerSecond)
        case "axisOpposition": ("Back and down not in opposite directions", .share)
        case "peakRatio": ("Downswing not faster than backswing", .ratio)
        case "backswingRotation": ("Backswing too short", .degrees)
        case "forwardRotation": ("Follow-through too short", .ratio)
        case "peakPosition": ("Fastest away from the ball", .ratio)
        case "backswingDuration": ("Backswing time", .seconds)
        case "downswingDuration": ("Downswing time", .seconds)
        case "tempoRatio": ("Tempo", .ratio)
        case "planarity": ("Downswing not in one plane", .share)
        case "addressRate": ("Movement at address", .share)
        case "addressAcceleration": ("Jolt at address", .gravity)
        case "noAddress": ("No address seen", .ratio)
        case "settle": ("Movement after the finish", .share)
        case "gap": ("Sensor data missing", .seconds)
        default: (reason, .ratio)
        }
    }

    func text(_ value: Double) -> String {
        switch unit {
        case .degreesPerSecond: String(format: "%.0f°/s", value * 180 / .pi)
        case .degrees: String(format: "%.0f°", value * 180 / .pi)
        case .seconds: String(format: "%.2f s", value)
        case .gravity: String(format: "%.2f g", value)
        case .ratio: String(format: "× %.2f", value)
        case .share: String(format: "%.2f", value)
        }
    }
}

/// Turns iPhone clock times of a recording into something readable. The clock restarts with the iPhone, so for an old
/// session only its own swings tell what time it was.
struct SessionClock {
    private let wallOffset: TimeInterval?
    private let origin: TimeInterval

    init(_ session: SessionRecord) {
        wallOffset = session.swings.first.map { $0.date.timeIntervalSince1970 - $0.timeline.impact }
        origin = session.events?.map(\.time).min() ?? 0
    }

    func text(at time: TimeInterval) -> String {
        if let wallOffset { Date(timeIntervalSince1970: time + wallOffset).formatted(date: .omitted, time: .standard) }
        else { String(format: "+%.0f s", time - origin) }
    }
}

extension DetectorTuning {
    /// Values that differ from the built-in ones.
    var changes: [(name: String, value: Double)] {
        [("peakRateScale", peakRateScale), ("backswingRotationScale", backswingRotationScale), ("minimumPeakRatio", minimumPeakRatio),
         ("minimumPlanarity", minimumPlanarity), ("maximumSettleFraction", maximumSettleFraction),
         ("maximumAddressRateFraction", maximumAddressRateFraction)].compactMap { name, value in value.map { (name, $0) } }
    }
}
