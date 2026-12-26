import DevDataCore
import DevDataFiles
import DevDataSamples
import DevDataSQL
import DevDataSQLChanges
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
        _ = try saver.save(edited, over: bytes)
        let saveTime = clock.now - saveStart
        let usedSaving = try #require(SystemMemory.used())

        print("""
        SCALE \(kind.rawValue): \(bytes.count / 1_000_000) MB file, read \(read - start), index \(done - read), \
        memory \(used.now / 1_000_000) MB, peak \(used.peak / 1_000_000) MB; save \(saveTime), peak \(usedSaving.peak / 1_000_000) MB
        """)
        #expect(done - start < .seconds(seconds))
        #expect(used.peak < megabytes * 1_000_000)
    }

    @Test func columnChangesOfAMillionRows() throws {
        var bytes: [UInt8] = []
        try SampleFile(.csv, rows: 1_000_000).write { bytes += $0 }
        var session = try EditSession(DataFile(bytes: bytes, options: .init(kind: .csv)))
        let clock = ContinuousClock(), start = clock.now
        try session.moveColumn(from: 0, to: 5)
        try session.deleteColumn(at: 1)
        try session.insertColumn(named: "new", at: 2)
        let changed = clock.now
        let result = try session.current.newBytes(memory: SystemMemory.memoryGuard)
        let written = clock.now
        let used = try #require(SystemMemory.used())
        #expect(try DataFile(bytes: result, options: .init(kind: .csv)).columns == session.current.columns)
        print("SCALE columns: changed in \(changed - start), new content in \(written - changed), peak \(used.peak / 1_000_000) MB")
    }

    /// No limit was agreed for these. The figures are printed for the build log.
    @Test(arguments: [(SampleFile.Format.csv, DataFile.Kind.csv), (.json, .json)]) func filteringAndRowChanges(
        format: SampleFile.Format,
        kind: DataFile.Kind,
    ) async throws {
        var bytes: [UInt8] = []
        SampleFile(format, rows: 1_000_000).write { bytes += $0 }
        var session = try EditSession(DataFile(bytes: bytes, options: .init(kind: kind)))
        let clock = ContinuousClock()
        for pattern in ["^Doña", "approved$", "no such text"] {
            var count = 0
            let time = try await clock.measure { count = try await RowFilter(pattern: pattern).positions(in: session.current).count }
            print("SCALE filter \(kind.rawValue) \(pattern): \(count) rows in \(time)")
            #expect((count == 0) == (pattern == "no such text"))
        }
        guard kind == .csv else { return }
        let rows = stride(from: 0, to: 1_000_000, by: 2).map(session.current.row(at:))
        print("SCALE deleting every second row: \(clock.measure { session.deleteRows(rows) })")
        print("SCALE undo: \(clock.measure { session.undo() })")
        session.redo()
        try print("SCALE adding a row: \(clock.measure { _ = try session.addRow(after: session.current.row(at: 400_000)) })")
        #expect(session.current.rowCount == 500_001)
        session.markSaved(session.snapshot)
        var saved: [UInt8] = []
        try print("SCALE composing and checking: \(clock.measure { saved = try session.savedBytes(memory: .unlimited) })")
        #expect(saved.count < bytes.count)
    }

    /// No limit was agreed for these. All of them happen while the user waits, so they have to be short.
    @Test func treeAndNewJSONRows() throws {
        var bytes: [UInt8] = []
        SampleFile(.json, rows: 1_000_000).write { bytes += $0 }
        var session = try EditSession(DataFile(bytes: bytes, options: .init(kind: .json)))
        let clock = ContinuousClock(), before = SystemMemory.used()?.now ?? 0
        var tree = JSONTree(session.current)
        let list = tree.file.row(of: tree[1].node) == nil ? 1 : 0
        func time(_ name: String, _ body: () throws -> Void) rethrows { try print("SCALE tree \(name): \(clock.measure { try body() })") }
        time("open the list") { tree.setOpen(tree[list].node, true) }
        #expect(tree.lineCount >= 1_000_001)
        time("open 200 rows") { for number in 1 ... 200 { tree.setOpen(tree[tree.lineCount - number * 5000].node, true) } }
        time("read 10,000 lines") { for line in stride(from: 0, to: 1_000_000, by: 100) { _ = tree.text(tree[line]) } }
        print("SCALE tree memory: \(((SystemMemory.used()?.now ?? 0) - before) / 1_000_000) MB")
        var row: RowID?
        try time("add a row") { row = try session.addRow(after: session.current.row(at: 700_000)) }
        let new = try #require(row), node = try #require(session.current.node(of: new))
        time("show the changed file") { tree.show(session.current, shown: nil) }
        time("reveal the new row") { #expect(tree.reveal(node) != nil) }
        for column in 0 ..< session.current.columnCount {
            try time("type a number over null in column \(column)") { try session.set(new, column: column, to: "5") }
        }
        session.deleteRows([session.current.row(at: 5)])
        session.markSaved(session.snapshot)
        var saved: [UInt8] = []
        try time("compose and check") { saved = try session.savedBytes(memory: SystemMemory.memoryGuard) }
        #expect(!saved.isEmpty)

        let numbers = Array("[\((0 ..< 1_000_000).map(String.init).joined(separator: ","))]".utf8)
        var plain = try JSONTree(EditedFile(DataFile(bytes: numbers, options: .init(kind: .json))))
        time("open a plain list of 1 million numbers") { plain.setOpen(plain[0].node, false); plain.setOpen(plain[0].node, true) }
        #expect(plain.lineCount == 1_000_001 && plain.text(plain[1_000_000]).value == "999999")
    }

    /// Whole columns at once. JSON has to find out the type of each null that is filled.
    @Test(arguments: [(SampleFile.Format.csv, DataFile.Kind.csv), (.json, .json)]) func cells(format: SampleFile.Format, kind: DataFile.Kind) throws {
        var bytes: [UInt8] = []
        SampleFile(format, rows: 1_000_000).write { bytes += $0 }
        var session = try EditSession(DataFile(bytes: bytes, options: .init(kind: kind)))
        let rows = (0 ..< 1_000_000).map(session.current.row), clock = ContinuousClock()
        func time(_ what: String, _ body: () throws -> Void) rethrows { try print("SCALE \(kind.rawValue) \(what): \(clock.measure(body))") }
        var copied = ""
        time("copy 2 columns") { copied = CellText.exact(rows, columns: 1 ..< 3, of: session.current) }
        var cells: [[String?]] = []
        time("read them again") { cells = CellText.cells(in: copied, isExact: true) }
        #expect(cells.count == rows.count)
        try time("empty them") { try session.clearCells(of: rows, columns: 1 ..< 3) }
        try time("paste them") { try session.setCells(of: rows, columns: 1 ..< 3) { cells[$0][$1 - 1] } }
        #expect(CellText.exact(rows, columns: 1 ..< 3, of: session.current) == copied)
        try time("fill down") { try session.fillDown(from: rows[0], to: Array(rows.dropFirst()), columns: 1 ..< 3) }
        for _ in 0 ..< 3 { session.undo() }
        #expect(!session.isDirty)
    }

    /// No limit was agreed for these either.
    @Test(arguments: [(SampleFile.Format.csv, DataFile.Kind.csv), (.json, .json)]) func queries(format: SampleFile.Format, kind: DataFile.Kind) throws {
        var bytes: [UInt8] = []
        SampleFile(format, rows: 1_000_000).write { bytes += $0 }
        var session = try EditSession(DataFile(bytes: bytes, options: .init(kind: kind)))
        let clock = ContinuousClock()
        for sql in [
            "SELECT * FROM data", "SELECT id FROM data WHERE amount > 50000 AND state = 'MS'", "SELECT state, count(*), avg(amount) FROM data GROUP BY state",
            "SELECT id, amount FROM data ORDER BY amount DESC", "SELECT count(*) FROM data a JOIN data b ON a.id = b.id",
        ] {
            var rows = 0
            let time = try clock.measure { rows = try SQL.select(sql, in: session.current, memory: SystemMemory.memoryGuard).rowCount }
            print("SCALE \(kind.rawValue) \(sql): \(rows) rows in \(time)")
        }
        for sql in ["UPDATE data SET amount = round(amount * 1.1, 2)", "DELETE FROM data WHERE year < 2010"] {
            var proposal: ProposedChanges?
            let time = try clock.measure {
                guard case let .changes(new, _) = try SQLStatement.run(sql, on: session.snapshot, naIsText: false, memory: SystemMemory.memoryGuard)
                else { return }
                proposal = new
            }
            let new = try #require(proposal)
            var isApplied = false
            let applying = clock.measure { isApplied = session.apply(new) }
            #expect(isApplied)
            print("SCALE \(kind.rawValue) \(sql): \(new.list.count) changes in \(time), applied in \(applying)")
        }
        session.markSaved(session.snapshot)
        var saved: [UInt8] = []
        let time = try clock.measure { saved = try session.savedBytes(memory: SystemMemory.memoryGuard) }
        #expect(!saved.isEmpty)
        print("SCALE \(kind.rawValue) composing and checking: \(time); peak \((SystemMemory.used()?.peak ?? 0) / 1_000_000) MB")
    }
}
