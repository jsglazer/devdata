import DevDataCore
import Foundation

/// File names that start with a time in UTC, so that they sort by date and can be read back.
private enum StampedName {
    private static let style = Date.ISO8601FormatStyle(dateSeparator: .omitted, dateTimeSeparator: .standard, timeSeparator: .omitted, timeZone: .gmt)

    static func stamp(_ date: Date) -> String { date.formatted(style) }
    static func date(_ name: String) -> Date? { name.split(separator: " ").first.flatMap { try? Date(String($0), strategy: style) } }

    /// Creates a file under the first free name. Never replaces one.
    static func create(_ bytes: [UInt8], in folder: URL, name: (_ attempt: Int) -> String) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for attempt in 1 ... 1000 {
            let url = folder.appending(path: name(attempt))
            do {
                try RawFile.create(url, bytes: bytes)
                return url
            } catch let error as CocoaError where error.code == .fileWriteFileExists { continue }
        }
        throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: folder.path])
    }
}

/// The versions before each save. Give it a folder in the app's own storage, one per data file.
public struct BackupFolder: BackupStore {
    /// How much the backups of one data file may take up together.
    public static let standardLimit = 2_000_000_000

    private let folder: URL
    private let limit: Int

    public init(_ folder: URL, limit: Int = Self.standardLimit) {
        self.folder = folder
        self.limit = limit
    }

    public func add(_ bytes: [UInt8], of file: String, at date: Date) throws {
        _ = try StampedName.create(bytes, in: folder) { attempt in
            attempt == 1 ? "\(StampedName.stamp(date)) \(file)" : "\(StampedName.stamp(date)) \(attempt) \(file)"
        }
    }

    public struct Version: Sendable, Identifiable, Equatable {
        public let id: URL
        public let date: Date
        public let size: Int
    }

    /// The kept versions, newest first.
    public func versions() throws -> [Version] {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey]).compactMap { url in
            guard let date = StampedName.date(url.lastPathComponent) else { return nil }
            return try Version(id: url, date: date, size: url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        }
        .sorted { ($0.date, $0.id.lastPathComponent) > ($1.date, $1.id.lastPathComponent) }
    }

    public func contents(of version: Version) throws -> [UInt8] {
        guard let bytes = try RawFile.read(version.id, memory: SystemMemory.memoryGuard) else { throw CocoaError(.fileReadNoSuchFile) }
        return bytes
    }

    /// Removes those that are too old, and then the oldest ones beyond the size limit. The newest that is not too old always stays.
    /// Removes only files whose names this type made.
    public func removeBackups(before date: Date) throws {
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            guard let made = StampedName.date(name), made < date else { continue }
            try FileManager.default.removeItem(at: folder.appending(path: name))
        }
        var total = 0, isFull = false
        for (index, version) in try versions().enumerated() {
            total += version.size
            if index > 0, total > limit { isFull = true }
            if isFull { try FileManager.default.removeItem(at: version.id) }
        }
    }
}

/// Copies of the version that lost in a conflict: beside the file where the app may write there, otherwise in the next folder.
public struct ConflictCopyFolders: ConflictCopyStore {
    private let folders: [URL]

    public init(_ folders: [URL]) { self.folders = folders }

    public func add(_ bytes: [UInt8], of file: String, at date: Date) throws -> String {
        let name = file as NSString
        var problem: any Error = CocoaError(.fileNoSuchFile)
        for folder in folders {
            do {
                return try StampedName.create(bytes, in: folder) { attempt in
                    let number = attempt == 1 ? "" : " \(attempt)"
                    return "\(name.deletingPathExtension) (conflict \(StampedName.stamp(date))\(number)).\(name.pathExtension)"
                }.path
            } catch { problem = error }
        }
        throw problem
    }
}
