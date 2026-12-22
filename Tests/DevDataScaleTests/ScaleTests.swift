import DevDataCore
import DevDataFiles
import DevDataSamples
import Foundation
import Testing

/// 1 million rows by 10 columns against the agreed limits. Run with: DEVDATA_SCALE=1 swift test -c release --filter DevDataScaleTests
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["DEVDATA_SCALE"] == "1"))
struct ScaleTests {
    /// CSV first: the peak covers the whole process, so the larger JSON has to come later.
    @Test func csvOpensWithinItsLimits() throws { try open(.csv, kind: .csv, seconds: 5, megabytes: 1000) }
    @Test func jsonOpensWithinItsLimits() throws { try open(.json, kind: .json, seconds: 10, megabytes: 1500) }

    private func open(_ format: SampleFile.Format, kind: DataFile.Kind, seconds: Double, megabytes: Int) throws {
        let rows = 1_000_000
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "sample.\(kind.rawValue)")
        try Data().write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        try SampleFile(format, rows: rows).write { try handle.write(contentsOf: $0) }
        try handle.close()

        let clock = ContinuousClock()
        let start = clock.now
        let bytes = try #require(try DiskFile(url).contents(memory: SystemMemory.memoryGuard))
        let read = clock.now
        let file = try DataFile(bytes: bytes, options: .init(kind: kind), memory: SystemMemory.memoryGuard)
        let done = clock.now
        let used = try #require(SystemMemory.used())

        #expect(file.rowCount == rows)
        #expect(file.columns == SampleFile.columns)
        for row in [0, 1, 499_999, 999_998, 999_999] { #expect(file.preview(row: row, column: 0) == "\(row + 1)") }

        // One value in the last row, all the way to the disk.
        var edited = EditedFile(file)
        try edited.set(#require(file.value(row: rows - 1, column: 1)), to: "ZZ")
        let saver = FileSaver(
            file: DiskFile(url), backups: BackupFolder(folder.appending(path: "Backups")), copies: ConflictCopyFolders([]),
            memory: SystemMemory.memoryGuard, now: { Date(timeIntervalSince1970: 0) },
        )
        let saveStart = clock.now
        _ = try saver.save(edited)
        let saveTime = clock.now - saveStart
        let usedSaving = try #require(SystemMemory.used())

        print("""
        SCALE \(kind.rawValue): \(bytes.count / 1_000_000) MB file, read \(read - start), index \(done - read), \
        memory \(used.now / 1_000_000) MB, peak \(used.peak / 1_000_000) MB; save \(saveTime), peak \(usedSaving.peak / 1_000_000) MB
        """)
        #expect(done - start < .seconds(seconds))
        #expect(used.peak < megabytes * 1_000_000)
    }
}
