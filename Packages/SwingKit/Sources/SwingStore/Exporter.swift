import Foundation
import SwingCore

enum Exporter {
    static let folder = FileManager.default.temporaryDirectory.appending(path: "SwingwrightExports", directoryHint: .isDirectory)

    static func write(_ sessions: [SessionRecord], format: ExportFormat, raw: @escaping (UUID) throws -> MotionCapture) throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        for old in (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? [] {
            let created = try? old.resourceValues(forKeys: [.creationDateKey]).creationDate
            if let created, created.timeIntervalSinceNow < -86_400 { try? manager.removeItem(at: old) }
        }
        let stamp = Date().formatted(.verbatim(
            "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
            locale: Locale(identifier: "en_US_POSIX"), timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        let name = "Swingwright-\(stamp)-\(UUID().uuidString.prefix(4))\(format == .jsonWithRaw ? "-raw" : "")"
        let url = folder.appending(path: name + (format == .csv ? ".csv" : ".json"))
        do {
            switch format {
            case .csv: try Data(csv(sessions).utf8).write(to: url, options: .atomic)
            case .json: try writeJSON(sessions, to: url, raw: nil)
            case .jsonWithRaw: try writeJSON(sessions, to: url, raw: raw)
            }
        } catch {
            try? manager.removeItem(at: url)
            throw error
        }
        return url
    }

    // MARK: CSV

    /// Fixed columns, then value, provenance and confidence for every metric in declaration order.
    static var csvHeader: [String] {
        ["session_id", "session_start", "session_simulated", "swing_id", "swing_number", "swing_time", "club",
         "simulated", "practice_swing", "swing_confidence (0-1)", "sensors", "session_notes"]
            + MetricKind.allCases.flatMap {
                ["\($0.rawValue) (\(unitName($0.unit)))", "\($0.rawValue)_provenance", "\($0.rawValue)_confidence (0-1)"]
            }
    }

    private static func unitName(_ unit: MetricUnit) -> String {
        switch unit {
        case .seconds: "s"
        case .ratio: "backswing:downswing"
        case .degrees: "deg"
        case .degreesPerSecond: "deg/s"
        case .metersPerSecond: "m/s"
        case .g: "g"
        case .score: "0-100"
        case .milliseconds: "ms"
        }
    }

    static func csv(_ sessions: [SessionRecord]) -> String {
        var rows = [csvHeader]
        for session in sessions {
            for swing in session.swings {
                var row = [session.id.uuidString, timestamp(session.startDate), String(session.isSimulated),
                           swing.id.uuidString, String(swing.index), timestamp(swing.date), swing.club.rawValue,
                           String(swing.isSimulated), String(swing.isPracticeSwing), number(swing.confidence),
                           session.sources.map(\.rawValue).joined(separator: " "), session.notes]
                for kind in MetricKind.allCases {
                    if let metric = swing.metric(kind), metric.value.isFinite {
                        row += [number(metric.value), metric.provenance.rawValue, number(metric.confidence)]
                    } else { row += ["", "", ""] }
                }
                rows.append(row)
            }
        }
        return rows.map { $0.map(escape).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }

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

    // MARK: JSON

    private static let rawFields = ["timestamp_s", "qw", "qx", "qy", "qz", "gyroX_rad_s", "gyroY_rad_s", "gyroZ_rad_s",
                                    "accelX_g", "accelY_g", "accelZ_g", "gravityX_g", "gravityY_g", "gravityZ_g"]

    /// Raw samples are streamed as compact rows, so an hour of data does not have to fit in memory as text.
    private static func writeJSON(_ sessions: [SessionRecord], to url: URL, raw: ((UUID) throws -> MotionCapture)?) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: fileProtection) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        func write(_ text: String) throws { try handle.write(contentsOf: Data(text.utf8)) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")

        try write("{\"app\":\"Swingwright\",\"formatVersion\":1,\"exportedAt\":\"\(timestamp(Date()))\",\"sessions\":")
        try handle.write(contentsOf: encoder.encode(sessions))
        if let raw {
            let fields = String(decoding: try encoder.encode(rawFields), as: UTF8.self)
            try write(",\"rawFields\":\(fields),\"raw\":[")
            var isFirst = true
            for session in sessions {
                let capture = try raw(session.id)
                for source in SensorSource.allCases where !capture[source].isEmpty {
                    try write("\(isFirst ? "" : ",")\n{\"sessionID\":\"\(session.id.uuidString)\",\"source\":\"\(source.rawValue)\",\"samples\":[")
                    isFirst = false
                    let samples = capture[source]
                    for start in stride(from: 0, to: samples.count, by: 2_000) {
                        let rows = samples[start..<min(start + 2_000, samples.count)].map(row).joined(separator: ",\n")
                        try write((start > 0 ? ",\n" : "") + rows)
                    }
                    try write("]}")
                }
            }
            try write("]")
        }
        try write("}\n")
    }

    private static func row(_ s: MotionSample) -> String {
        // Stored as Float32, so shorter text loses nothing.
        let values = [s.attitude.w, s.attitude.x, s.attitude.y, s.attitude.z, s.rotationRate.x, s.rotationRate.y, s.rotationRate.z,
                      s.userAcceleration.x, s.userAcceleration.y, s.userAcceleration.z, s.gravity.x, s.gravity.y, s.gravity.z]
        return "[\(s.timestamp)," + values.map { $0.isFinite ? "\(Float($0))" : "null" }.joined(separator: ",") + "]"
    }
}
