import Foundation
import SwingCore

/// Files the golfer can read, share or use to tune detection. None names a person or a device.
///
/// **JSON**, `formatVersion` 2. Dates are ISO 8601. Other times are seconds on the iPhone's monotonic clock and
/// comparable within one session.
/// - `app`, `appVersion`, `exportedAt`, `device` (hardware model), `system` (name and version)
/// - `detectionSettings`, `calibrations`: as they are at export, which may differ from when a session was recorded
/// - `sessions`: sessions with swings, metrics, notes and, since version 2, `events`: what the detector accepted and
///   rejected, with the failed check, its value and limit, and what the golfer flagged
/// - `rawFields`, `raw` (raw export only): one entry per session and source; each sample is a row in the order
///   of `rawFields`. `wallClockOffset_s` is wall clock minus monotonic clock of the recording device, if it was sent.
///
/// Version 1 had no `appVersion`, `device`, `system`, `detectionSettings`, `calibrations` or `events`.
///
/// **CSV** has one row per swing. **Raw CSV** has one row per sample, by session, source and time.
struct Exporter {
    struct DetectionSettings: Encodable {
        var handedness: Handedness, watchWrist: WristSide, watchCrown: CrownSide, phonePlacement: PhonePlacement
        var detectionSensitivity: Double, detectorTuning: [String: DetectorTuning]
        init(_ s: UserSettings) {
            handedness = s.handedness; watchWrist = s.watchWrist; watchCrown = s.watchCrown; phonePlacement = s.phonePlacement
            detectionSensitivity = s.detectionSensitivity; detectorTuning = s.detectorTuning
        }
    }

    private struct Header: Encodable {
        var app = "Swingwright", formatVersion = 2, exportedAt = Date()
        var appVersion: String?
        var device = Exporter.deviceModel, system = Exporter.systemVersion
        var detectionSettings: DetectionSettings
        var calibrations: [SensorCalibration]
    }

    var settings: UserSettings
    var calibrations: [SensorCalibration]
    var recordings: RawRecordings

    mutating func write(_ sessions: [SessionRecord], format: ExportFormat, folder: URL) throws -> URL {
        let suffix = switch format {
        case .csv: ".csv"
        case .rawCSV: "-raw.csv"
        case .json: ".json"
        case .jsonWithRaw: "-raw.json"
        }
        let file = try OutputFile(folder: folder, suffix: suffix)
        do {
            switch format {
            case .csv: try writeCSV(sessions, to: file)
            case .rawCSV: try writeRawCSV(sessions, to: file)
            case .json: try writeJSON(sessions, to: file, includesRaw: false)
            case .jsonWithRaw: try writeJSON(sessions, to: file, includesRaw: true)
            }
            return try file.finish()
        } catch {
            file.discard()
            throw error
        }
    }

    // MARK: Device

    /// Hardware model such as "iPhone17,1"; never the name the owner gave it.
    static var deviceModel: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    static var systemVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        #if os(iOS)
        let name = "iOS"
        #elseif os(watchOS)
        let name = "watchOS"
        #else
        let name = "macOS"
        #endif
        return "\(name) \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    // MARK: CSV

    /// Fixed columns, then value, provenance and confidence for every metric in declaration order.
    static var csvHeader: [String] {
        ["session_id", "session_start", "session_simulated", "swing_id", "swing_number", "swing_time", "club", "label", "start_direction",
         "simulated", "practice_swing", "swing_confidence (0-1)", "sensors", "session_notes"]
            + MetricKind.allCases.flatMap {
                ["\($0.rawValue) (\(unitName($0.unit)))", "\($0.rawValue)_provenance", "\($0.rawValue)_confidence (0-1)"]
            }
    }

    private static func unitName(_ unit: MetricUnit) -> String {
        switch unit {
        case .seconds: "s"
        case .ratio: "ratio to 1"
        case .degrees: "deg"
        case .degreesPerSecond: "deg/s"
        case .metersPerSecond: "m/s"
        case .g: "g"
        case .score: "0-100"
        case .milliseconds: "ms"
        }
    }

    private func writeCSV(_ sessions: [SessionRecord], to file: OutputFile) throws {
        try file.write(Self.line(Self.csvHeader))
        for session in sessions {
            for swing in session.swings {
                var row = [session.id.uuidString, Self.timestamp(session.startDate), String(session.isSimulated),
                           swing.id.uuidString, String(swing.index), Self.timestamp(swing.date), swing.club.rawValue, swing.label ?? "", swing.startLine?.rawValue ?? "",
                           String(swing.isSimulated), String(swing.isPracticeSwing), Self.number(swing.confidence),
                           session.sources.map(\.rawValue).joined(separator: " "), session.notes]
                for kind in MetricKind.allCases {
                    if let metric = swing.metric(kind), metric.value.isFinite {
                        row += [Self.number(metric.value), metric.provenance.rawValue, Self.number(metric.confidence)]
                    } else { row += ["", "", ""] }
                }
                try file.write(Self.line(row))
            }
        }
    }

    private static func line(_ fields: [String]) -> String { fields.map(escape).joined(separator: ",") + "\r\n" }

    /// RFC 4180. Scalars, because "\r\n" is a single `Character`.
    private static func escape(_ field: String) -> String {
        let needsQuotes = field.unicodeScalars.contains { [",", "\"", "\r", "\n"].contains($0) }
        return needsQuotes ? "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : field
    }

    /// Always a decimal point, whatever the region.
    private static func number(_ value: Double) -> String { value.isFinite ? String(value) : "" }

    private static func timestamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    // MARK: Raw samples

    private static let rawFields = ["timestamp_s", "qw", "qx", "qy", "qz", "gyroX_rad_s", "gyroY_rad_s", "gyroZ_rad_s",
                                    "accelX_g", "accelY_g", "accelZ_g", "gravityX_g", "gravityY_g", "gravityZ_g"]

    /// In the order of `rawFields`. Values other than the time are stored as Float32, so the short text loses nothing.
    private static func fields(_ s: MotionSample, missing: String) -> String {
        var text = "\(s.timestamp)"
        for value in [s.attitude.w, s.attitude.x, s.attitude.y, s.attitude.z, s.rotationRate.x, s.rotationRate.y, s.rotationRate.z,
                      s.userAcceleration.x, s.userAcceleration.y, s.userAcceleration.z, s.gravity.x, s.gravity.y, s.gravity.z] {
            text += ","
            text += value.isFinite ? "\(Float(value))" : missing
        }
        return text
    }

    private mutating func writeRawCSV(_ sessions: [SessionRecord], to file: OutputFile) throws {
        try file.write(Self.line(["session_id", "session_start", "session_simulated", "source"] + Self.rawFields))
        var isEmpty = true
        for session in sessions {
            for source in SensorSource.allCases {
                let prefix = "\(session.id.uuidString),\(Self.timestamp(session.startDate)),\(session.isSimulated),\(source.rawValue),"
                try recordings.read(session.id, source) { samples in
                    isEmpty = false
                    var text = ""
                    for sample in samples { text += prefix + Self.fields(sample, missing: "") + "\r\n" }
                    try file.write(text)
                }
            }
        }
        if isEmpty { throw SwingError.storage("There is no raw motion recording to export.") }
    }

    // MARK: JSON

    private mutating func writeJSON(_ sessions: [SessionRecord], to file: OutputFile, includesRaw: Bool) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")

        try file.write(encoder.encode(Header(appVersion: appVersion, detectionSettings: DetectionSettings(settings), calibrations: calibrations)).dropLast())
        try file.write(",\"sessions\":[")
        for (i, session) in sessions.enumerated() {
            try file.write(i == 0 ? "\n" : ",\n")
            try autoreleasepool { try file.write(encoder.encode(session)) }
        }
        try file.write("]")
        if includesRaw {
            try file.write(",\"rawFields\":\(String(decoding: encoder.encode(Self.rawFields), as: UTF8.self)),\"raw\":[")
            var isFirst = true
            for session in sessions {
                for source in SensorSource.allCases {
                    let offset = try recordings.wallClockOffset(session.id, source).map { ",\"wallClockOffset_s\":\($0)" } ?? ""
                    var isOpen = false
                    try recordings.read(session.id, source) { samples in
                        var text = ""
                        if !isOpen {
                            text = "\(isFirst ? "" : ",")\n{\"sessionID\":\"\(session.id.uuidString)\",\"source\":\"\(source.rawValue)\"\(offset),\"samples\":["
                        }
                        for (i, sample) in samples.enumerated() {
                            text += (isOpen || i > 0 ? ",\n[" : "[") + Self.fields(sample, missing: "null") + "]"
                        }
                        isOpen = true
                        isFirst = false
                        try file.write(text)
                    }
                    if isOpen { try file.write("]}") }
                }
            }
            try file.write("]")
        }
        try file.write("}\n")
    }
}
