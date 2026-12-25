import Foundation
import SwingCore

/// Temporary in-memory stand-in; replaced by the SwiftData implementation.
public actor SwingStore: SessionStoring {
    private var settings = UserSettings(), calibrations: [SensorSource: SensorCalibration] = [:]
    private var records: [UUID: SessionRecord] = [:], raw: [UUID: MotionCapture] = [:]
    /// `directory` nil uses Application Support.
    public init(directory: URL? = nil, inMemory: Bool = false) throws {}
    public func loadSettings() -> UserSettings { settings }
    public func saveSettings(_ settings: UserSettings) { self.settings = settings }
    public func loadCalibrations() -> [SensorSource: SensorCalibration] { calibrations }
    public func saveCalibration(_ calibration: SensorCalibration) { calibrations[calibration.source] = calibration }
    public func sessions() -> [SessionRecord] { records.values.sorted { $0.startDate > $1.startDate } }
    public func session(id: UUID) -> SessionRecord? { records[id] }
    public func save(_ session: SessionRecord) { records[session.id] = session }
    public func deleteSession(id: UUID) { records[id] = nil; raw[id] = nil }
    public func deleteAllData() { records = [:]; raw = [:]; calibrations = [:]; settings = .init() }
    public func appendRaw(_ batch: MotionBatch) { raw[batch.sessionID, default: .init()].streams[batch.source, default: []] += batch.samples }
    public func rawCapture(sessionID: UUID) -> MotionCapture { raw[sessionID] ?? .init() }
    public func export(sessionIDs: [UUID], format: ExportFormat) throws -> URL { throw SwingError.storage("Not implemented") }
}
