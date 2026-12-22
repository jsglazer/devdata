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
    private let folder: URL

    public init(_ folder: URL) { self.folder = folder }

    public func add(_ bytes: [UInt8], of file: String, at date: Date) throws {
        _ = try StampedName.create(bytes, in: folder) { attempt in
            attempt == 1 ? "\(StampedName.stamp(date)) \(file)" : "\(StampedName.stamp(date)) \(attempt) \(file)"
        }
    }

    /// Removes only files whose names this type made.
    public func removeBackups(before date: Date) throws {
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            guard let made = StampedName.date(name), made < date else { continue }
            try FileManager.default.removeItem(at: folder.appending(path: name))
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
