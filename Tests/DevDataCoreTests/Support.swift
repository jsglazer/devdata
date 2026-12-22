@testable import DevDataCore
import Foundation

func open(_ bytes: [UInt8], _ kind: DataFile.Kind, _ encoding: TextEncoding? = nil) throws -> DataFile {
    try DataFile(bytes: bytes, options: .init(kind: kind, encoding: encoding))
}

func open(_ text: String, _ kind: DataFile.Kind) throws -> DataFile { try open(Array(text.utf8), kind) }

extension DataFile {
    var allValues: [ValueID] { (0 ..< valueCount).map(ValueID.init) }
    var texts: [[String?]] { (0 ..< rowCount).map { row in columns.indices.map { preview(row: row, column: $0) } } }
}

func problem(_ body: () throws -> some Any) -> OpenProblem? {
    do { _ = try body(); return nil } catch { return error as? OpenProblem }
}

/// Generator with a fixed seed, so a failure repeats.
struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ (state >> 29)
    }
}

/// A disk in memory that can fail, or be changed by "another program", at any step.
final class FakeDisk: DataFileAccess, BackupStore, ConflictCopyStore, @unchecked Sendable {
    enum Step: String, CaseIterable { case compare, backup, stage, readBack, replace, prune, copy, read }
    struct Failure: Error, Equatable { let step: Step }

    /// Used from one test thread only.
    var file: [UInt8]?
    var failing: Step?
    var before: [Step: () -> Void] = [:]
    /// What the staged file holds instead, as if the drive had damaged it.
    var damaged: [UInt8]?
    private(set) var steps: [Step] = []
    private(set) var backups: [[UInt8]] = []
    private(set) var copies: [[UInt8]] = []
    private(set) var pruneDate: Date?
    private(set) var staged: [UInt8]?

    init(_ file: [UInt8]?) { self.file = file }

    let name = "data.csv"

    private func step(_ step: Step) throws {
        steps.append(step)
        before.removeValue(forKey: step)?()
        if failing == step { throw Failure(step: step) }
    }

    func contents() throws -> [UInt8]? { try step(.read); return file }

    func compare(with expected: [UInt8]) throws -> DiskState {
        try step(.compare)
        guard let file else { return .missing }
        return file == expected ? .same : .changed
    }

    func stage(_ bytes: [UInt8]) throws -> any StagedFile {
        try step(.stage)
        staged = damaged ?? bytes
        return Staged(disk: self)
    }

    func add(_ bytes: [UInt8], of _: String, at _: Date) throws { try step(.backup); backups.append(bytes) }
    func removeBackups(before date: Date) throws { try step(.prune); pruneDate = date }
    func add(_ bytes: [UInt8], of _: String, at _: Date) throws -> String { try step(.copy); copies.append(bytes); return "copy" }

    private struct Staged: StagedFile {
        let disk: FakeDisk
        func holds(_ bytes: [UInt8]) throws -> Bool { try disk.step(.readBack); return disk.staged == bytes }
        func replaceOriginal(check: () throws -> Void) throws {
            try disk.step(.replace)
            try check()
            disk.file = disk.staged
        }

        func discard() { disk.staged = nil }
    }
}
