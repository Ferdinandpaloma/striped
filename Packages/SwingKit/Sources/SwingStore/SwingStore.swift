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
        let raw = location.appending(path: "Raw", directoryHint: .isDirectory)
        do {
            try RawRecordings.makeRoot(raw)
            try? FileManager.default.removeItem(at: Self.staging(in: location)) // from a restore that was cut off
            container = try SessionDatabase.makeContainer(url: inMemory ? nil : location.appending(path: "Sessions.store"))
        } catch { throw Self.failure("Your practice history could not be opened.", error) }
        recordings = RawRecordings(root: raw)
    }

    /// Beside the recordings, so that finished copies can be moved into place.
    private static func staging(in directory: URL) -> URL { directory.appending(path: "Raw/restoring", directoryHint: .isDirectory) }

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

    public func rawCapture(sessionID: UUID, in range: ClosedRange<TimeInterval>) throws -> MotionCapture {
        do { return try recordings.capture(sessionID, in: range) } catch { throw Self.failure("The motion recording could not be read.", error) }
    }

    public func nextRawTime(sessionID: UUID, from time: TimeInterval) throws -> TimeInterval? {
        do { return try recordings.nextTime(sessionID, from: time) } catch { throw Self.failure("The motion recording could not be read.", error) }
    }

    /// Oldest session first.
    public func export(sessionIDs: [UUID], format: ExportFormat) async throws -> URL {
        let wanted = Set(sessionIDs)
        let chosen = Array(try await sessions().filter { wanted.contains($0.id) }.reversed())
        guard !chosen.isEmpty else { throw SwingError.storage("There are no saved sessions to export.") }
        let calibrations = try loadCalibrations()
        do {
            var exporter = Exporter(settings: try loadSettings(), calibrations: SensorSource.allCases.compactMap { calibrations[$0] },
                                    recordings: recordings)
            return try exporter.write(chosen, format: format, folder: exports)
        } catch { throw Self.failure("The export could not be created.", error) }
    }

    // MARK: Backup

    /// A session being recorded is included as far as it is saved.
    public func backup() async throws -> URL {
        do {
            let writer = try BackupWriter(folder: exports)
            do {
                try writer.write(.info, StoreJSON.encoder.encode(Backup.Info(createdAt: Date(), appVersion: appVersion)))
                try writer.write(.settings, StoreJSON.encoder.encode(loadSettings()))
                let calibrations = try loadCalibrations()
                try writer.write(.calibrations, StoreJSON.encoder.encode(SensorSource.allCases.compactMap { calibrations[$0] }))
                for id in try await database.sessionIDs() {
                    try Task.checkCancellation()
                    guard let session = try await database.session(id: id) else { continue } // deleted meanwhile
                    for source in SensorSource.allCases {
                        let recording = recordings.file(id, source)
                        guard FileManager.default.fileExists(atPath: recording.path) else { continue }
                        try writer.write(recording: recording, session: id, source: source)
                    }
                    try writer.write(.session, StoreJSON.encoder.encode(session), session: id)
                }
                try writer.write(.end)
                return try writer.file.finish()
            } catch {
                writer.file.discard()
                throw error
            }
        } catch let error as CancellationError { throw error }
        catch { throw Self.failure("The backup could not be created.", error) }
    }

    /// Checks the whole file first, then adds one session at a time, its recordings before the session itself.
    /// Stopped halfway, it leaves complete sessions only, and running it again adds the rest.
    ///
    /// Settings are used only when none were ever saved here, calibrations only for sensors without one.
    public func restore(from url: URL) async throws -> Int {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        let staging = Self.staging(in: directory).appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let manager = FileManager.default
        defer { try? manager.removeItem(at: staging) }
        do {
            let handle = try Self.open(url)
            defer { try? handle.close() }
            let reader = try BackupReader(handle)
            try reader.validate()
            try reader.rewind()

            var added = 0, staged: [(file: URL, session: UUID, source: SensorSource)] = []
            while true {
                try Task.checkCancellation()
                let header = try reader.next()
                switch Backup.Kind(rawValue: header.kind) {
                case .settings:
                    let data = try reader.document()
                    if !manager.fileExists(atPath: settingsURL.path), let settings = SettingsFile.decode(data) { try saveSettings(settings) }
                case .calibrations:
                    let list = try? StoreJSON.decoder.decode(LossyArray<SensorCalibration>.self, from: reader.document()).elements
                    let present = try loadCalibrations()
                    for calibration in list ?? [] where present[calibration.source] == nil { try saveCalibration(calibration) }
                case .recording:
                    guard let id = header.session, let source = header.source.flatMap(SensorSource.init) else { throw Backup.damaged }
                    guard try await !database.contains(id) else { try reader.payload(); continue }
                    try manager.createDirectory(at: staging, withIntermediateDirectories: true, attributes: fileProtection)
                    let copy = staging.appending(path: "\(source.rawValue).swb")
                    guard manager.createFile(atPath: copy.path, contents: nil, attributes: fileProtection) else { throw CocoaError(.fileWriteUnknown) }
                    let output = try FileHandle(forWritingTo: copy)
                    defer { try? output.close() }
                    try reader.payload { try output.write(contentsOf: $0) }
                    staged.append((copy, id, source))
                case .session:
                    var session = try reader.session(header)
                    session.closeIfInterrupted()
                    if try await !database.contains(session.id) {
                        for item in staged where item.session == session.id { try recordings.install(item.file, session: item.session, source: item.source) }
                        if try await database.insert(session) { added += 1 }
                    }
                    staged = []
                case .end: return added
                default: try reader.payload()
                }
            }
        } catch let error as CancellationError { throw error }
        catch { throw Self.failure("The backup could not be restored completely. Sessions already added are kept, and you can try again.", error) }
    }

    /// Goes through file coordination, which also downloads a file that is still in iCloud. An open file stays
    /// readable afterwards.
    private static func open(_ url: URL) throws -> FileHandle {
        var coordination: NSError?, result: Result<FileHandle, any Error> = .failure(CocoaError(.fileReadUnknown))
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordination) { actual in
            result = Result {
                guard try actual.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw CocoaError(.fileReadCorruptFile) }
                return try FileHandle(forReadingFrom: actual)
            }
        }
        if let coordination { throw coordination }
        return try result.get()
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
