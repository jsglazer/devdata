import DevDataCore
@testable import DevDataFiles
import Foundation
import Testing

/// The save path on the real disk, always in a new temporary folder.
final class DiskTests {
    private let folder: URL
    private let old = Array("a,b\n1,x\n2,y\n".utf8), new = Array("a,b\nQ,x\n2,y\n".utf8), theirs = Array("a,b\n5,x\n2,y\n".utf8)
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var file: URL { folder.appending(path: "data.csv") }
    private var backups: URL { folder.appending(path: "Backups") }

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "devdata-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(old).write(to: file)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func edited() throws -> EditedFile {
        let bytes = try #require(try DiskFile(file).contents())
        var edited = try EditedFile(DataFile(bytes: bytes, options: .init(kind: .csv)))
        try edited.set(#require(edited.original.value(row: 0, column: 0)), to: "Q")
        return edited
    }

    private func saver(_ url: URL? = nil, at date: Date? = nil) -> FileSaver {
        let date = date ?? now
        return FileSaver(file: DiskFile(url ?? file), backups: BackupFolder(backups), copies: ConflictCopyFolders([folder]), memory: SystemMemory.memoryGuard) {
            date
        }
    }

    private func bytes(_ url: URL) throws -> [UInt8] { try Array(Data(contentsOf: url)) }
    private func names(_ url: URL) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: url.path).sorted() }

    @Test func savesInPlaceAndLeavesNothingBehind() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        #expect(try saver().save(edited(), over: old).warning == nil)
        #expect(try bytes(file) == new)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o640)
        #expect(try names(folder) == ["Backups", "data.csv"])
        #expect(try names(backups) == ["20270115T080000Z data.csv"])
        #expect(try bytes(backups.appending(path: "20270115T080000Z data.csv")) == old)
    }

    @Test func backupsLastThirtyDaysAndOthersFilesStay() throws {
        _ = try saver().save(edited(), over: old)
        try Data(old).write(to: file)
        _ = try saver().save(edited(), over: old)
        try Data(old).write(to: backups.appending(path: "notes.txt"))
        #expect(try names(backups) == ["20270115T080000Z 2 data.csv", "20270115T080000Z data.csv", "notes.txt"])
        try Data(old).write(to: file)
        _ = try saver(at: now.addingTimeInterval(31 * 24 * 60 * 60)).save(edited(), over: old)
        #expect(try names(backups) == ["20270215T080000Z data.csv", "notes.txt"])
    }

    @Test func aChangedFileIsKept() throws {
        let edited = try edited()
        try Data(theirs).write(to: file)
        #expect(throws: SaveProblem.self) { try self.saver().save(edited, over: self.old) }
        #expect(try bytes(file) == theirs)
        _ = try saver().saveKeepingDiskVersionAsCopy(edited, over: old)
        #expect(try bytes(file) == new)
        #expect(try bytes(folder.appending(path: "data (conflict 20270115T080000Z).csv")) == theirs)
    }

    @Test func aDeletedFileIsNotedAndCanBeSavedAgain() throws {
        let edited = try edited()
        try FileManager.default.removeItem(at: file)
        #expect(try DiskFile(file).contents() == nil)
        #expect(throws: SaveProblem.self) { try self.saver().save(edited, over: self.old) }
        #expect(!FileManager.default.fileExists(atPath: file.path))
        _ = try saver().saveKeepingDiskVersionAsCopy(edited, over: old)
        #expect(try bytes(file) == new)
    }

    @Test func aLockedFileIsRefused() throws {
        let edited = try edited()
        try FileManager.default.setAttributes([.posixPermissions: 0o440], ofItemAtPath: file.path)
        #expect(throws: SaveProblem.self) { try self.saver().save(edited, over: self.old) }
        #expect(try bytes(file) == old)
        #expect(try names(folder) == ["Backups", "data.csv"])
    }

    @Test func withoutABackupNothingIsSaved() throws {
        try Data().write(to: backups) // a file where the folder should be
        #expect(throws: SaveProblem.self) { try self.saver().save(self.edited(), over: self.old) }
        #expect(try bytes(file) == old)
    }

    @Test func aLinkStaysALink() throws {
        let link = folder.appending(path: "link.csv")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        _ = try saver(link).save(edited(), over: old)
        #expect(try bytes(file) == new)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == file.path)
    }

    @Test func copiesGoToTheNextFolderIfTheFirstIsClosed() throws {
        let closed = folder.appending(path: "closed"), open = folder.appending(path: "open")
        try FileManager.default.createDirectory(at: closed, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o500])
        let copies = ConflictCopyFolders([closed, open])
        #expect(try copies.add(old, of: "data.csv", at: now) == open.appending(path: "data (conflict 20270115T080000Z).csv").path)
        #expect(try copies.add(new, of: "data.csv", at: now) == open.appending(path: "data (conflict 20270115T080000Z 2).csv").path)
        #expect(throws: (any Error).self) { try ConflictCopyFolders([closed]).add(self.old, of: "data.csv", at: self.now) }
    }

    @Test func refusesBeforeReadingWhenMemoryIsShort() {
        #expect(throws: OpenProblem.self) { try DiskFile(self.file).contents(memory: MemoryGuard { 1000 }) }
    }

    @Test func backupsAreListedNewestFirst() throws {
        let folder = BackupFolder(backups)
        #expect(try folder.versions().isEmpty)
        try folder.add(old, of: "data.csv", at: now)
        try folder.add(new, of: "data.csv", at: now.addingTimeInterval(60))
        try Data(old).write(to: backups.appending(path: "notes.txt"))
        let versions = try folder.versions()
        #expect(versions.map(\.date) == [now.addingTimeInterval(60), now] && versions.map(\.size) == [12, 12])
        #expect(try versions.map(folder.contents) == [new, old])
    }

    @Test func theOldestBackupsMakeRoom() throws {
        func dates(limit: Int) throws -> [Date] {
            let folder = BackupFolder(backups, limit: limit)
            try folder.removeBackups(before: now)
            return try folder.versions().map(\.date)
        }
        let times = (0 ..< 4).map { now.addingTimeInterval(Double($0) * 60) }
        for time in times { try BackupFolder(backups).add(old, of: "data.csv", at: time) }
        let other = backups.appending(path: "notes.txt")
        try Data(count: 100).write(to: other)
        #expect(try dates(limit: 48) == times.reversed())
        #expect(try dates(limit: 47) == times.suffix(3).reversed())
        #expect(try dates(limit: 1) == [times[3]], "The newest stays, however large it is")
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    @Test func storageKeepsFilesWithTheSameNameApart() throws {
        let storage = AppFolders(folder.appending(path: "App")), other = folder.appending(path: "other/data.csv")
        try storage.backups(of: file).add(old, of: "data.csv", at: now)
        #expect(try storage.backups(of: file).versions().count == 1)
        #expect(try storage.backups(of: other).versions().isEmpty)
        try storage.removeBackups(before: now.addingTimeInterval(1))
        #expect(try storage.backups(of: file).versions().isEmpty)
    }

    @Test func unsavedChangesSurvive() throws {
        let storage = AppFolders(folder.appending(path: "App")), recovery = storage.recovery(of: file)
        var session = try EditSession(DataFile(bytes: old, options: .init(kind: .csv)))
        try session.set(session.current.row(at: 0), column: 0, to: "\0e\u{301}\r\n😀")
        session.markSaved(session.snapshot)
        let row = try session.addRow(after: session.current.row(at: 0))
        try session.set(row, column: 1, to: "new")
        #expect(!recovery.exists)
        try recovery.begin(old)
        #expect(!recovery.exists, "Without changes there is nothing to offer")
        try recovery.keep(session, digest: RecoveryFolder.digest(old))
        #expect(try storage.filesWithUnsavedChanges() == [file])

        let again = try recovery.session(EditSession.self, memory: .unlimited)
        #expect(again.isDirty && !again.canUndo)
        #expect(try again.savedBytes(memory: .unlimited) == session.savedBytes(memory: .unlimited))
        for (a, b) in [(again.current, session.current), (again.saved, session.saved)] {
            #expect(a.rowCount == b.rowCount)
            for position in 0 ..< a.rowCount { for column in 0 ..< 2 {
                #expect(a.text(a.row(at: position), column: column).map { Array($0.utf8) } == b.text(b.row(at: position), column: column)
                    .map { Array($0.utf8) })
            } }
        }
        try recovery.remove()
        try recovery.remove()
        #expect(try !recovery.exists && storage.filesWithUnsavedChanges().isEmpty)
    }

    @Test func damagedUnsavedChangesAreRefused() throws {
        let root = folder.appending(path: "App"), recovery = AppFolders(root).recovery(of: file)
        var session = try EditSession(DataFile(bytes: old, options: .init(kind: .csv)))
        try session.set(session.current.row(at: 0), column: 0, to: "Q")
        try recovery.begin(old)
        try recovery.keep(session, digest: RecoveryFolder.digest(old))
        let kept = try #require(FileManager.default.contentsOfDirectory(at: root.appending(path: "Unsaved Changes"), includingPropertiesForKeys: nil).first)
        try Data(old.dropLast()).write(to: kept.appending(path: "base"))
        #expect(throws: (any Error).self) { try recovery.session(EditSession.self, memory: .unlimited) }
    }
}
