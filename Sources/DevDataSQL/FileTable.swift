import DevDataCore
import SQLite3

/// Names of tables and columns as SQL can use them. SQL does not tell `ID` from `id`, so the second one becomes `id (2)`.
public struct SQLNames: Sendable, Equatable {
    public struct Table: Sendable, Equatable {
        public let name: String
        public let columns: [String]
    }

    /// A CSV file or a JSON list is the table `data`. Lists inside a JSON object have their own names.
    public let tables: [Table]

    public init(_ file: DataFile) { self.init(file, columns: file.columns(of:)) }
    /// With the columns as they are now.
    public init(_ file: EditedFile) { self.init(file.original, columns: file.columns(of:)) }

    private init(_ file: DataFile, columns: (_ table: Int) -> [String]) {
        let names = Self.unique((0 ..< file.tableCount).map { file.tableName($0) ?? "data" }, empty: "table")
        tables = names.enumerated().map { Table(name: $1, columns: Self.unique(columns($0), empty: "column")) }
    }

    private static func unique(_ names: [String], empty: String) -> [String] {
        var used: Set<String> = []
        return names.enumerated().map { index, name in
            // SQLite keeps names with this start for itself, and a NUL would end a name.
            var base = name.allSatisfy(\.isWhitespace) ? "\(empty) \(index + 1)" : String(String.UnicodeScalarView(name.unicodeScalars.filter { $0 != "\0" }))
            if base.lowercased().hasPrefix("sqlite_") { base = "\(empty) \(base)" }
            var unique = base, number = 2
            while !used.insert(unique.lowercased()).inserted { unique = "\(base) (\(number))"; number += 1 }
            return unique
        }
    }
}

/// One table of the opened file for SQLite, which reads the cells it needs from the file. Nothing is copied.
final class FileTable {
    let name: String
    let columns: [String]
    let rowCount: Int
    private let file: EditedFile
    private let number: Int
    let naIsText: Bool
    /// Only for tables that the grid does not show.
    private let rows: [RowID]?
    /// The rows of each value of a column, for joins.
    private var indexes: [Int: [[UInt8]: [Int32]]] = [:]
    private var lookups: [Int: Int] = [:]

    init(_ file: EditedFile, number: Int, names: SQLNames.Table, naIsText: Bool) {
        self.file = file
        self.number = number
        self.naIsText = naIsText
        name = names.name
        columns = names.columns
        rows = number == 0 ? nil : file.rows(of: number)
        rowCount = rows?.count ?? file.rowCount
    }

    func row(_ position: Int) -> RowID { rows?[position] ?? file.row(at: position) }

    /// Nil for a value that is null, missing or blank, and for NA.
    func text(_ position: Int, column: Int) -> String? { text(of: row(position), column: column) }

    func text(of row: RowID, column: Int) -> String? {
        guard let text = file.textOrNull(row, column: column), !ValueRule.isMissing(text, naIsText: naIsText) else { return nil }
        return text
    }

    /// Rows that can have this value in a column, or nil for all. SQLite compares them again itself.
    /// The first questions are not worth an index: a condition with one fixed value asks only once.
    func rows(with key: [UInt8], in column: Int, checkpoint: () throws -> Void) throws -> [Int32]? {
        if let index = indexes[column] { return index[key] ?? [] }
        lookups[column, default: 0] += 1
        guard lookups[column, default: 0] > 2 else { return nil }
        var index: [[UInt8]: [Int32]] = [:]
        for position in 0 ..< rowCount {
            if position & 0xFFF == 0 { try checkpoint() }
            guard let text = text(position, column: column) else { continue }
            index[ValueRule.key(of: text), default: []].append(Int32(position))
        }
        indexes[column] = index
        return index[key] ?? []
    }
}

extension ValueRule {
    static func key(of text: String) -> [UInt8] {
        var text = text
        return text.withUTF8 { key(UnsafeRawBufferPointer($0)) }
    }
}

// MARK: SQLite's side

/// A `sqlite3_vtab` or `sqlite3_vtab_cursor` with a Swift object behind it. SQLite needs its own part first.
private enum Extended<Base> {
    private static var offset: Int { MemoryLayout<Base>.stride }

    static func make(_ base: Base, _ object: AnyObject) -> UnsafeMutablePointer<Base> {
        let memory = UnsafeMutableRawPointer.allocate(byteCount: offset + MemoryLayout<UnsafeMutableRawPointer>.size, alignment: 16)
        memory.storeBytes(of: Unmanaged.passRetained(object).toOpaque(), toByteOffset: offset, as: UnsafeMutableRawPointer.self)
        return memory.bindMemory(to: Base.self, capacity: 1).initialized(to: base)
    }

    static func object<Object: AnyObject>(_ pointer: UnsafeMutablePointer<Base>, as _: Object.Type) -> Object {
        unmanaged(pointer).takeUnretainedValue()
    }

    static func free(_ pointer: UnsafeMutablePointer<Base>) {
        (unmanaged(pointer) as Unmanaged<AnyObject>).release()
        UnsafeMutableRawPointer(pointer).deallocate()
    }

    private static func unmanaged<Object: AnyObject>(_ pointer: UnsafeMutablePointer<Base>) -> Unmanaged<Object> {
        Unmanaged.fromOpaque(UnsafeMutableRawPointer(pointer).load(fromByteOffset: offset, as: UnsafeMutableRawPointer.self))
    }
}

private extension UnsafeMutablePointer {
    func initialized(to value: Pointee) -> Self { initialize(to: value); return self }
}

private final class Cursor {
    let table: FileTable
    var position = 0
    /// The rows to go through, or nil for all.
    var found: [Int32]?

    init(_ table: FileTable) { self.table = table }
    var row: Int { found.map { Int($0[position]) } ?? position }
    var isAtEnd: Bool { position >= found?.count ?? table.rowCount }
}

/// The functions SQLite calls to read a `FileTable`.
enum FileTableModule {
    /// Never freed and never changed, as SQLite requires.
    nonisolated(unsafe) static let pointer: UnsafePointer<sqlite3_module> = {
        var module = sqlite3_module()
        module.iVersion = 1
        module.xCreate = connect
        module.xConnect = connect
        module.xBestIndex = { _, info in FileTableModule.chooseIndex(info) }
        module.xDisconnect = { table in table.map(Extended.free); return SQLITE_OK }
        module.xDestroy = module.xDisconnect
        module.xOpen = { table, cursor in
            guard let table, let cursor else { return SQLITE_ERROR }
            cursor.pointee = Extended.make(sqlite3_vtab_cursor(), Cursor(Extended.object(table, as: Run.Connection.self).table))
            return SQLITE_OK
        }
        module.xClose = { cursor in cursor.map(Extended.free); return SQLITE_OK }
        module.xFilter = { cursor, column, _, _, values in FileTableModule.filter(cursor, column: Int(column), values?.pointee) }
        module.xNext = { cursor in
            cursor.map { Extended.object($0, as: Cursor.self).position += 1 }
            return SQLITE_OK
        }
        module.xEof = { cursor in cursor.map { Extended.object($0, as: Cursor.self).isAtEnd } == false ? 0 : 1 }
        module.xColumn = { cursor, context, column in
            guard let cursor = cursor.map({ Extended.object($0, as: Cursor.self) }) else { return SQLITE_ERROR }
            guard var text = cursor.table.text(cursor.row, column: Int(column)) else { sqlite3_result_null(context); return SQLITE_OK }
            text.withUTF8 { SQLText.result(context, $0) }
            return SQLITE_OK
        }
        // The row's number, as the grid shows it.
        module.xRowid = { cursor, row in
            guard let cursor else { return SQLITE_ERROR }
            row?.pointee = Int64(Extended.object(cursor, as: Cursor.self).row) + 1
            return SQLITE_OK
        }
        module.xUpdate = { table, count, values, _ in FileTableModule.update(table, Array(UnsafeBufferPointer(start: values, count: Int(count)))) }
        let pointer = UnsafeMutablePointer<sqlite3_module>.allocate(capacity: 1)
        pointer.initialize(to: module)
        return UnsafePointer(pointer)
    }()

    private static let connect: @convention(c) (
        OpaquePointer?, UnsafeMutableRawPointer?, Int32, UnsafePointer<UnsafePointer<CChar>?>?,
        UnsafeMutablePointer<UnsafeMutablePointer<sqlite3_vtab>?>?, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
    ) -> Int32 = { database, run, _, _, table, _ in
        guard let run, let table, let connection = Run.from(run).connecting else { return SQLITE_ERROR }
        let columns = connection.table.columns.map { "\(SQLText.name($0)) TEXT COLLATE \(PreparedSQL.ruleName)" }.joined(separator: ", ")
        let result = sqlite3_declare_vtab(database, "CREATE TABLE x(\(columns))")
        if result == SQLITE_OK { table.pointee = Extended.make(sqlite3_vtab(), connection) }
        return result
    }

    /// Offers a quick way for `column = value`, which makes joins of two lists possible.
    private static func chooseIndex(_ info: UnsafeMutablePointer<sqlite3_index_info>?) -> Int32 {
        guard let info else { return SQLITE_ERROR }
        info.pointee.idxNum = -1
        info.pointee.estimatedCost = 1_000_000
        info.pointee.estimatedRows = 1_000_000
        for index in 0 ..< Int(info.pointee.nConstraint) {
            guard let constraint = info.pointee.aConstraint?[index], constraint.usable != 0, constraint.iColumn >= 0,
                  Int32(constraint.op) == SQLITE_INDEX_CONSTRAINT_EQ else { continue }
            // For `IN` SQLite would ask for one value after the other, and the rows would come in that order instead of the order of the file.
            guard sqlite3_vtab_in(info, Int32(index), -1) == 0 else { continue }
            // With another rule, such as NOCASE, more rows can match.
            guard let rule = sqlite3_vtab_collation(info, Int32(index)), String(cString: rule) == PreparedSQL.ruleName else { continue }
            info.pointee.aConstraintUsage?[index].argvIndex = 1
            info.pointee.idxNum = constraint.iColumn
            info.pointee.estimatedCost = 100
            info.pointee.estimatedRows = 10
            break
        }
        return SQLITE_OK
    }

    private static func filter(_ pointer: UnsafeMutablePointer<sqlite3_vtab_cursor>?, column: Int, _ value: OpaquePointer?) -> Int32 {
        guard let pointer, let table = pointer.pointee.pVtab else { return SQLITE_ERROR }
        let cursor = Extended.object(pointer, as: Cursor.self), run = Extended.object(table, as: Run.Connection.self).run
        cursor.position = 0
        cursor.found = nil
        guard column >= 0 else { return SQLITE_OK }
        guard let key = SQLText.bytes(value).map(ValueRule.key) else { cursor.found = []; return SQLITE_OK }
        return run.guarded { cursor.found = try cursor.table.rows(with: key, in: column, checkpoint: run.checkpoint) }
    }

    private static func update(_ pointer: UnsafeMutablePointer<sqlite3_vtab>?, _ values: [OpaquePointer?]) -> Int32 {
        guard let pointer, let first = values.first else { return SQLITE_ERROR }
        let connection = Extended.object(pointer, as: Run.Connection.self), run = connection.run
        return run.guarded {
            guard let receiver = run.receiver, sqlite3_value_type(first) != SQLITE_NULL else { throw SQLProblem.onlyReading }
            let row = connection.table.row(Int(sqlite3_value_int64(first)) - 1)
            if values.count == 1 { try receiver.delete(row); return }
            guard sqlite3_value_int64(first) == sqlite3_value_int64(values[1]) else { throw SQLProblem("The row number cannot be changed.") }
            // Only the columns that the statement names. For the others SQLite passes on what it read, where NA is already NULL.
            for (index, column) in connection.table.columns.enumerated() where run.assigned.contains(column.lowercased()) {
                do {
                    let new = try SQLText.storable(values[index + 2])
                    // NULL has no text of its own, so a cell that is NULL already keeps its NA or its blanks.
                    let staysNull = new == nil && connection.table.text(of: row, column: index) == nil
                    try receiver.update(row, column: index, to: new, staysAsItIs: staysNull)
                } catch let problem as EditProblem {
                    throw SQLProblem("Row \(sqlite3_value_int64(first)), column “\(column)”: \(problem.message)")
                }
            }
        }
    }
}
