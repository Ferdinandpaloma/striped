import Foundation

/// A new file in the export folder, written piece by piece.
struct OutputFile {
    let url: URL
    private let handle: FileHandle

    /// `suffix` ends the name, extension included. Files older than a day are removed first.
    init(folder: URL, suffix: String) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: fileProtection)
        for old in (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? [] {
            let created = try? old.resourceValues(forKeys: [.creationDateKey]).creationDate
            if let created, created.timeIntervalSinceNow < -86_400 { try? manager.removeItem(at: old) }
        }
        let stamp = Date().formatted(.verbatim(
            "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
            locale: Locale(identifier: "en_US_POSIX"), timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        url = folder.appending(path: "Swingwright-\(stamp)-\(UUID().uuidString.prefix(4))\(suffix)")
        guard manager.createFile(atPath: url.path, contents: nil, attributes: fileProtection) else { throw CocoaError(.fileWriteUnknown) }
        handle = try FileHandle(forWritingTo: url)
    }

    func write(_ data: Data) throws { try handle.write(contentsOf: data) }
    func write(_ text: String) throws { try write(Data(text.utf8)) }
    func finish() throws -> URL { try handle.close(); return url }

    func discard() {
        try? handle.close()
        try? FileManager.default.removeItem(at: url)
    }
}
