import Foundation

/// A user's file on disk. The real one is `DiskFile`; tests use one that can fail at every step.
public protocol DataFileAccess: Sendable {
    var name: String { get }
    /// Nil if there is no file.
    func contents() throws -> [UInt8]?
    /// Compares what is on disk now, without file coordination, so it can run inside a coordinated replacement.
    func compare(with expected: [UInt8]) throws -> DiskState
    /// Writes a complete new file beside the user's file, which is not touched.
    func stage(_ bytes: [UInt8]) throws -> any StagedFile
}

/// A complete new file that is not in place yet.
public protocol StagedFile: Sendable {
    /// Reads the new file back from the disk and compares it.
    func holds(_ bytes: [UInt8]) throws -> Bool
    /// Puts the new file in place of the user's file, in one step, unless `check` throws. The check runs at the last possible moment.
    func replaceOriginal(check: () throws -> Void) throws
    func discard()
}

public enum DiskState: Sendable, Equatable { case same, changed, missing }

/// Keeps the version before each save, in the app's own storage.
public protocol BackupStore: Sendable {
    func add(_ bytes: [UInt8], of file: String, at date: Date) throws
    func removeBackups(before date: Date) throws
}

/// Keeps the version that loses when a file was changed in two places.
public protocol ConflictCopyStore: Sendable {
    /// Returns where the copy is, for the message to the user. Never replaces a file.
    func add(_ bytes: [UInt8], of file: String, at date: Date) throws -> String
}

/// Why a file was not saved. In every case the file on disk is as it was and the edits are still open.
public enum SaveProblem: Error {
    /// Another program changed or removed the file. The user has to choose a version.
    case conflict(DiskState)
    case noBackup(any Error)
    case noConflictCopy(any Error)
    case notWritten(any Error)
    /// The new content did not read back as expected.
    case checkFailed

    public var message: String {
        switch self {
        case .conflict(.missing): "The file was not saved, because it is no longer where it was. Your changes are still here."
        case .conflict: "The file was not saved, because another program changed it. Your changes are still here. Choose which version to keep."
        case let .noBackup(error):
            "The file was not saved, because the previous version could not be backed up first. Your changes are still here. \(error.localizedDescription)"
        case let .noConflictCopy(error):
            "Nothing was changed, because the other version could not be kept as a copy. Your changes are still here. \(error.localizedDescription)"
        case let .notWritten(error): "The file was not saved. Your changes are still here. \(error.localizedDescription)"
        case .checkFailed: "The file was not saved, because the new version did not pass its check. Your changes are still here."
        }
    }
}

public struct SavedFile: Sendable {
    /// What the disk holds now.
    public let bytes: [UInt8]
    /// Where the other version is, after a conflict.
    public var copy: String?
    /// Something that did not affect the file itself, for example that old backups could not be removed.
    public let warning: String?
}

/// The one save path. Every change to a user's file goes through `write`.
public struct FileSaver: Sendable {
    public static let backupLifetime: TimeInterval = 30 * 24 * 60 * 60

    private let file: any DataFileAccess
    private let backups: any BackupStore
    private let copies: any ConflictCopyStore
    private let memory: MemoryGuard
    private let now: @Sendable () -> Date

    public init(
        file: any DataFileAccess, backups: any BackupStore, copies: any ConflictCopyStore, memory: MemoryGuard, now: @escaping @Sendable () -> Date,
    ) {
        self.file = file
        self.backups = backups
        self.copies = copies
        self.memory = memory
        self.now = now
    }

    /// Saves the changes if the file on disk is still what is expected. If the content would be the same, nothing is written.
    /// - Parameter expected: what the disk held after the last save, or when the file was opened.
    public func save(_ edited: some SavableContent, over expected: [UInt8]) throws -> SavedFile {
        let new = try edited.newBytes(memory: memory)
        guard new != expected else { return SavedFile(bytes: expected, warning: nil) }
        return try write(new, over: expected, previous: expected)
    }

    /// After a conflict: keeps the disk's version as a copy, then saves the user's version over it.
    /// - Parameter expected: what the disk held before the other program changed it. It is backed up if the file is gone.
    public func saveKeepingDiskVersionAsCopy(_ edited: some SavableContent, over expected: [UInt8]) throws -> SavedFile {
        let new = try edited.newBytes(memory: memory)
        guard let found = try attempt(SaveProblem.notWritten, { try file.contents() }) else { return try write(new, over: nil, previous: expected) }
        let copy = try attempt(SaveProblem.noConflictCopy) { try copies.add(found, of: file.name, at: now()) }
        var saved = try write(new, over: found, previous: found)
        saved.copy = copy
        return saved
    }

    /// Puts an earlier version back, exactly as it was. The version it replaces is backed up like before every save.
    public func restore(_ earlier: [UInt8], over expected: [UInt8]) throws -> SavedFile {
        guard earlier != expected else { return SavedFile(bytes: expected, warning: nil) }
        return try write(earlier, over: expected, previous: expected)
    }

    /// After a conflict: keeps the user's version as a copy and leaves the disk's version alone. Returns where the copy is.
    public func keepEditsAsCopy(_ edited: some SavableContent) throws -> String {
        let new = try edited.newBytes(memory: memory)
        return try attempt(SaveProblem.noConflictCopy) { try copies.add(new, of: file.name, at: now()) }
    }

    /// - Parameter expected: what must still be on disk, or nil if no file may be there.
    private func write(_ new: [UInt8], over expected: [UInt8]?, previous: [UInt8]) throws -> SavedFile {
        try checkDisk(expected)
        try attempt(SaveProblem.noBackup) { try backups.add(previous, of: file.name, at: now()) }
        let staged = try attempt(SaveProblem.notWritten) { try file.stage(new) }
        defer { staged.discard() }
        guard try attempt(SaveProblem.notWritten, { try staged.holds(new) }) else { throw SaveProblem.checkFailed }
        try attempt(SaveProblem.notWritten) { try staged.replaceOriginal { try checkDisk(expected) } }
        do {
            try backups.removeBackups(before: now().addingTimeInterval(-Self.backupLifetime))
            return SavedFile(bytes: new, warning: nil)
        } catch {
            return SavedFile(bytes: new, warning: "The file was saved, but old backups could not be removed. \(error.localizedDescription)")
        }
    }

    private func checkDisk(_ expected: [UInt8]?) throws {
        // Any file at all is a change when none may be there.
        let state = try attempt(SaveProblem.notWritten) { try file.compare(with: expected ?? []) }
        guard state == (expected == nil ? .missing : .same) else { throw SaveProblem.conflict(expected == nil ? .changed : state) }
    }

    private func attempt<Result>(_ problem: (any Error) -> SaveProblem, _ body: () throws -> Result) throws -> Result {
        do { return try body() } catch let known as SaveProblem { throw known } catch { throw problem(error) }
    }
}
