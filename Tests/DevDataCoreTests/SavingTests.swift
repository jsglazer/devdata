@testable import DevDataCore
import Foundation
import Testing

struct SavingTests {
    private let old = Array("a,b\n1,x\n2,y\n".utf8)
    private let new = Array("a,b\n1,x\n2,Z\n".utf8)
    private let theirs = Array("a,b\n9,x\n2,y\n".utf8)
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func edited() throws -> EditedFile {
        var edited = try EditedFile(open(old, .csv))
        try edited.set(#require(edited.original.value(row: 1, column: 1)), to: "Z")
        return edited
    }

    private func saver(_ disk: FakeDisk) -> FileSaver {
        let now = now
        return FileSaver(file: disk, backups: disk, copies: disk, memory: .unlimited) { now }
    }

    private func saveProblem(_ body: () throws -> some Any) -> SaveProblem? {
        do { _ = try body(); return nil } catch { return error as? SaveProblem }
    }

    @Test func savesAndKeepsTheOldVersion() throws {
        let disk = FakeDisk(old)
        let saved = try saver(disk).save(edited())
        #expect(disk.file == new && saved.file.bytes == new && saved.warning == nil)
        #expect(disk.backups == [old])
        #expect(disk.staged == nil)
        #expect(disk.pruneDate == now.addingTimeInterval(-30 * 24 * 60 * 60))
        // The disk is checked first, and once more inside the replacement.
        #expect(disk.steps == [.compare, .backup, .stage, .readBack, .replace, .compare, .prune])
    }

    @Test func withoutEditsNothingIsTouched() throws {
        let disk = FakeDisk(old)
        _ = try saver(disk).save(EditedFile(open(old, .csv)))
        #expect(disk.steps.isEmpty)
    }

    @Test(arguments: [FakeDisk.Step.compare, .backup, .stage, .readBack, .replace]) func aFailureLeavesTheOriginal(step: FakeDisk.Step) throws {
        let disk = FakeDisk(old)
        disk.failing = step
        let edited = try edited()
        let problem = try #require(saveProblem { try saver(disk).save(edited) })
        switch problem {
        case let .noBackup(error): #expect(step == .backup && error as? FakeDisk.Failure == .init(step: step))
        case let .notWritten(error): #expect(step != .backup && error as? FakeDisk.Failure == .init(step: step))
        default: Issue.record("\(problem)")
        }
        #expect(disk.file == old && disk.staged == nil && edited.edits.count == 1)
        disk.failing = nil
        _ = try saver(disk).save(edited)
        #expect(disk.file == new)
    }

    @Test func aFailureWhileRemovingOldBackupsIsOnlyAWarning() throws {
        let disk = FakeDisk(old)
        disk.failing = .prune
        #expect(try saver(disk).save(edited()).warning != nil)
        #expect(disk.file == new)
    }

    @Test func aDamagedNewFileIsNotUsed() {
        let disk = FakeDisk(old)
        disk.damaged = Array(new.dropLast())
        guard case .checkFailed = saveProblem({ try saver(disk).save(edited()) }) else { Issue.record("Not noticed"); return }
        #expect(disk.file == old)
    }

    @Test(arguments: [FakeDisk.Step.compare, .backup, .stage, .readBack, .replace], [true, false])
    func aChangeByAnotherProgramIsNeverOverwritten(step: FakeDisk.Step, isDeleted: Bool) throws {
        let found = isDeleted ? nil : theirs
        let disk = FakeDisk(old)
        disk.before[step] = { [unowned disk] in disk.file = found }
        let edited = try edited()
        guard case let .conflict(state) = saveProblem({ try saver(disk).save(edited) }) else { Issue.record("Not noticed"); return }
        #expect(state == (isDeleted ? .missing : .changed))
        #expect(disk.file == found)

        // The user's version wins; the other one is kept as a copy.
        _ = try saver(disk).saveKeepingDiskVersionAsCopy(edited)
        #expect(disk.file == new)
        #expect(disk.copies == (isDeleted ? [] : [theirs]))
        #expect(disk.backups.last == (isDeleted ? old : theirs))
    }

    @Test func theDiskVersionCanWin() throws {
        let disk = FakeDisk(theirs)
        #expect(try saver(disk).keepEditsAsCopy(edited()) == "copy")
        #expect(disk.file == theirs && disk.copies == [new])
    }

    @Test func aSecondChangeDuringTheChoiceIsNoticedToo() {
        let disk = FakeDisk(theirs)
        disk.before[.replace] = { [unowned disk, old] in disk.file = old }
        guard case .conflict(.changed) = saveProblem({ try saver(disk).saveKeepingDiskVersionAsCopy(edited()) }) else { Issue.record("Not noticed"); return }
        #expect(disk.file == old && disk.copies == [theirs])

        let gone = FakeDisk(nil)
        gone.before[.replace] = { [unowned gone, theirs] in gone.file = theirs }
        guard case .conflict(.changed) = saveProblem({ try saver(gone).saveKeepingDiskVersionAsCopy(edited()) }) else { Issue.record("Not noticed"); return }
        #expect(gone.file == theirs)
    }

    @Test func withoutACopyNothingIsReplaced() {
        let disk = FakeDisk(theirs)
        disk.failing = .copy
        for attempt in [{ _ = try saver(disk).saveKeepingDiskVersionAsCopy(edited()) }, { _ = try saver(disk).keepEditsAsCopy(edited()) }] {
            guard case .noConflictCopy = saveProblem(attempt) else { Issue.record("Not noticed"); return }
        }
        #expect(disk.file == theirs)
    }
}
