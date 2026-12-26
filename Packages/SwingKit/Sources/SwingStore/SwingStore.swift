import Foundation
import SwiftData
import SwingCore

/// Local persistence: SwiftData for sessions and swings, small JSON files for settings and calibrations,
/// append-only binary files for raw motion.
public actor SwingStore: SessionStoring {
    private let directory: URL
    private let isTemporary: Bool
    private let container: ModelContainer
    /// Created on first use, off the main thread: a model actor runs on the queue that created it.
    private var openDatabase: SessionDatabase?
    private var recordings: RawRecordings

    /// Separate per store, so clearing one never removes another's files.
    private var exports: URL {
        (isTemporary ? directory : FileManager.default.temporaryDirectory)
            .appending(path: "SwingwrightExports", directoryHint: .isDirectory)
    }
    private var settingsURL: URL { directory.appending(path: "settings.json") }
    private var calibrationsURL: URL { directory.appending(path: "calibrations.json") }

    /// `directory` nil uses Application Support. `inMemory` leaves nothing behind once the store is released.
    public init(directory: URL? = nil, inMemory: Bool = false) throws {
        isTemporary = inMemory
        let location = inMemory
            ? FileManager.default.temporaryDirectory.appending(path: "SwingStore-\(UUID().uuidString)", directoryHint: .isDirectory)
            : directory ?? URL.applicationSupportDirectory.appending(path: "Swingwright", directoryHint: .isDirectory)
        self.directory = location
        var raw = location.appending(path: "Raw", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true, attributes: fileProtection)
            // Roughly 50 MB per hour and only needed to re-run analysis. Results stay in backups.
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try raw.setResourceValues(values)
            container = try SessionDatabase.makeContainer(url: inMemory ? nil : location.appending(path: "Sessions.store"))
        } catch { throw Self.failure("Your practice history could not be opened.", error) }
        recordings = RawRecordings(root: raw)
    }

    deinit { if isTemporary { try? FileManager.default.removeItem(at: directory) } }

    private var database: SessionDatabase {
        if let openDatabase { return openDatabase }
        let new = SessionDatabase(modelContainer: container)
        openDatabase = new
        return new
    }

    // MARK: Settings and calibration

    /// An unreadable file is set aside and defaults are returned, so the app always starts.
    public func loadSettings() throws -> UserSettings {
        guard let data = try read(settingsURL, "Your settings could not be read.") else { return UserSettings() }
        if let settings = SettingsFile.decode(data) { return settings }
        setAside(settingsURL)
        return UserSettings()
    }

    public func saveSettings(_ settings: UserSettings) throws {
        try write(settings, to: settingsURL, "Your settings could not be saved.")
    }

    public func loadCalibrations() throws -> [SensorSource: SensorCalibration] {
        guard let data = try read(calibrationsURL, "Sensor calibrations could not be read.") else { return [:] }
        guard let list = try? JSONDecoder().decode(LossyArray<SensorCalibration>.self, from: data).elements else {
            setAside(calibrationsURL)
            return [:]
        }
        return Dictionary(list.map { ($0.source, $0) }, uniquingKeysWith: { _, last in last })
    }

    public func saveCalibration(_ calibration: SensorCalibration) throws {
        var all = try loadCalibrations()
        all[calibration.source] = calibration
        try write(SensorSource.allCases.compactMap { all[$0] }, to: calibrationsURL, "The calibration could not be saved.")
    }

    // MARK: Sessions

    public func sessions() async throws -> [SessionRecord] {
        do { return try await database.sessions() } catch { throw Self.failure("Practice history could not be read.", error) }
    }

    public func session(id: UUID) async throws -> SessionRecord? {
        do { return try await database.session(id: id) } catch { throw Self.failure("The session could not be read.", error) }
    }

    public func save(_ session: SessionRecord) async throws {
        do { try await database.save(session) } catch { throw Self.failure("The session could not be saved.", error) }
    }

    public func deleteSession(id: UUID) async throws {
        do {
            try await database.delete(id: id)
            try recordings.delete(id)
        } catch { throw Self.failure("The session could not be deleted.", error) }
    }

    public func deleteAllData() async throws {
        do {
            try await database.delete(id: nil)
            try recordings.delete(nil)
            let manager = FileManager.default
            for file in try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) where file.pathExtension == "json" {
                try manager.removeItem(at: file)
            }
            if manager.fileExists(atPath: exports.path) { try manager.removeItem(at: exports) }
        } catch { throw Self.failure("Not all data could be deleted.", error) }
    }

    // MARK: Raw motion and export

    public func appendRaw(_ batch: MotionBatch) throws {
        do { try recordings.append(batch) } catch { throw Self.failure("The motion recording could not be saved.", error) }
    }

    public func rawCapture(sessionID: UUID) throws -> MotionCapture {
        do { return try recordings.capture(sessionID) } catch { throw Self.failure("The motion recording could not be read.", error) }
    }

    public func rawCapture(sessionID: UUID, in range: ClosedRange<TimeInterval>) throws -> MotionCapture {
        do { return try recordings.capture(sessionID, in: range) } catch { throw Self.failure("The motion recording could not be read.", error) }
    }

    public func backup() async throws -> URL { throw SwingError.invalidState("Backup is not available.") }
    public func restore(from url: URL) async throws -> Int { throw SwingError.invalidState("Restore is not available.") }

    /// Oldest session first.
    public func export(sessionIDs: [UUID], format: ExportFormat) async throws -> URL {
        let wanted = Set(sessionIDs)
        let chosen = Array(try await sessions().filter { wanted.contains($0.id) }.reversed())
        guard !chosen.isEmpty else { throw SwingError.storage("There are no saved sessions to export.") }
        do { return try Exporter.write(chosen, format: format, folder: exports, raw: { [recordings] in try recordings.capture($0) }) }
        catch { throw Self.failure("The export could not be created.", error) }
    }

    // MARK: Helpers

    private func read(_ url: URL, _ message: String) throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        catch { throw Self.failure(message, error) }
    }

    private func write(_ value: some Encodable, to url: URL, _ message: String) throws {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            var options: Data.WritingOptions = [.atomic]
            #if os(iOS)
            options.insert(.completeFileProtectionUntilFirstUserAuthentication)
            #endif
            try encoder.encode(value).write(to: url, options: options)
        } catch { throw Self.failure(message, error) }
    }

    /// Keeps the damaged file for support instead of overwriting it.
    private func setAside(_ url: URL) {
        let name = url.deletingPathExtension().lastPathComponent
        let target = directory.appending(path: "\(name).damaged.json")
        try? FileManager.default.removeItem(at: target)
        try? FileManager.default.moveItem(at: url, to: target)
    }

    private static func failure(_ message: String, _ error: any Error) -> SwingError {
        if let known = error as? SwingError { return known }
        if (error as? CocoaError)?.code == .fileWriteOutOfSpace || (error as? POSIXError)?.code == .ENOSPC {
            return .storage("\(message) This device is out of storage space.")
        }
        return .storage("\(message) \(error.localizedDescription)")
    }
}
