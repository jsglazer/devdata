import CryptoKit
import DevDataCore
import Foundation

/// Where the app keeps its own files for each data file: earlier versions, unsaved changes, and copies after a conflict.
public struct AppFolders: Sendable {
    private let root: URL
    private let copies: URL

    /// - Parameter conflictCopies: where the user can find a copy that cannot be beside its file. Without one it is a folder like the others.
    public init(_ root: URL, conflictCopies: URL? = nil) {
        self.root = root
        copies = conflictCopies ?? root.appending(path: "Conflict Copies")
    }

    public func backups(of file: URL) -> BackupFolder { BackupFolder(root.appending(path: "Backups").appending(path: Self.key(file))) }
    public func recovery(of file: URL) -> RecoveryFolder { RecoveryFolder(recoveries.appending(path: Self.key(file)), file: file) }

    public func conflictCopies(of file: URL) -> ConflictCopyFolders {
        ConflictCopyFolders([file.resolvingSymlinksInPath().deletingLastPathComponent(), copies])
    }

    /// The copy of all saved queries on this device.
    public var queries: URL { root.appending(path: "Saved Queries") }
    /// The folders that the user has given access to.
    public var allowedFolders: URL { root.appending(path: "Allowed Folders.plist") }
    /// The files opened last.
    public var recentFiles: URL { root.appending(path: "Recent Files.plist") }

    /// What the user chose for a file. The file itself never says so.
    public func settings(of file: URL) throws -> FileSettings {
        do { return try PropertyListDecoder().decode(FileSettings.self, from: Data(contentsOf: settingsURL(file))) } catch let error as NSError
            where error.isMissingFile
        {
            return FileSettings()
        }
    }

    public func keep(_ settings: FileSettings, of file: URL) throws {
        try FileManager.default.createDirectory(at: settingsURL(file).deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListEncoder().encode(settings).write(to: settingsURL(file), options: .atomic)
    }

    private func settingsURL(_ file: URL) -> URL { root.appending(path: "File Settings").appending(path: Self.key(file) + ".plist") }

    /// The files whose unsaved changes are kept, for example after a crash.
    public func filesWithUnsavedChanges() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: recoveries.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: recoveries, includingPropertiesForKeys: nil)
            .compactMap(RecoveryFolder.file).sorted { $0.path < $1.path }
    }

    /// Removes backups that are too old, also of files that were not saved again since.
    public func removeBackups(before date: Date) throws {
        let folder = root.appending(path: "Backups")
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        for url in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            try BackupFolder(url).removeBackups(before: date)
        }
    }

    private var recoveries: URL { root.appending(path: "Unsaved Changes") }

    /// A folder name for a file: the same for each opening, and different for files with the same name in other folders.
    private static func key(_ file: URL) -> String {
        SHA256.hash(data: Data(file.resolvingSymlinksInPath().path.utf8)).map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
    }
}

public struct FileSettings: Codable, Equatable, Sendable {
    /// Whether SQL takes NA for an ordinary text, for example the country code of Namibia.
    public var naIsText: Bool

    /// Which saved queries belong to the file, if DevData had to ask.
    public var queries: UUID?

    public init(naIsText: Bool = false, queries: UUID? = nil) {
        self.naIsText = naIsText
        self.queries = queries
    }
}

/// The unsaved changes of one file, kept until they are saved or discarded. Holds the content the changes were made in as well,
/// so that they fit even if another program changes the file afterwards.
public struct RecoveryFolder: Sendable {
    private struct Contents<Record: Codable>: Codable {
        let path: String
        /// Finds a base that was not written completely.
        let baseDigest: Data
        let session: Record
    }

    private struct Owner: Decodable { let path: String }

    private let folder: URL
    private let file: URL
    private var base: URL { folder.appending(path: "base") }
    private var changes: URL { folder.appending(path: Self.changesName) }
    private static let changesName = "changes.plist"

    init(_ folder: URL, file: URL) {
        self.folder = folder
        self.file = file
    }

    public var exists: Bool { FileManager.default.fileExists(atPath: changes.path) }

    /// Writes the opened file's bytes. Called once, before the first change is kept. Earlier changes are removed first, because they belong to other bytes.
    public func begin(_ bytes: [UInt8]) throws {
        try remove()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try RawFile.create(base, bytes: bytes)
    }

    public func keep(_ session: some DocumentSession, digest: Data) throws {
        let contents = Contents(path: file.path, baseDigest: digest, session: session.record)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(contents).write(to: changes, options: .atomic)
    }

    public static func digest(_ bytes: [UInt8]) -> Data { Data(SHA256.hash(data: bytes)) }

    public func session<Session: DocumentSession>(_: Session.Type = Session.self, memory: MemoryGuard) throws -> Session {
        let contents = try PropertyListDecoder().decode(Contents<Session.Record>.self, from: Data(contentsOf: changes))
        guard let bytes = try RawFile.read(base, memory: memory), Self.digest(bytes) == contents.baseDigest else { throw CocoaError(.fileReadCorruptFile) }
        return try Session(bytes: bytes, record: contents.session, memory: memory)
    }

    public func remove() throws {
        do { try FileManager.default.removeItem(at: folder) } catch let error as NSError where error.isMissingFile {}
    }

    /// The file that a folder with kept changes belongs to.
    static func file(_ folder: URL) -> URL? {
        guard let data = try? Data(contentsOf: folder.appending(path: changesName)),
              let contents = try? PropertyListDecoder().decode(Owner.self, from: data) else { return nil }
        return URL(filePath: contents.path)
    }
}
