import DevDataCore
import SQLite3

/// Takes the changes of an UPDATE or DELETE. Without one, a statement can only read.
package protocol ChangeReceiver: AnyObject {
    func delete(_ row: RowID) throws
    /// - Parameter staysAsItIs: the row was found, but the cell needs no change.
    func update(_ row: RowID, column: Int, to new: String?, staysAsItIs: Bool) throws
}

public enum SQL {
    /// Runs a SELECT. Everything else is refused. Call it in a background task; it stops soon after the task is cancelled.
    /// - Parameter naIsText: whether NA is an ordinary text instead of NULL.
    public static func select(_ sql: String, in file: EditedFile, naIsText: Bool = false, memory: MemoryGuard = .unlimited) throws -> QueryResult {
        try Run(file, naIsText: naIsText, memory: memory, receiver: nil).run(sql).result
    }

    /// The rule for comparing values, for the user.
    public static let rule = [
        "Two numbers compare as numbers: 10 is greater than 9, and 0.50 equals 0.5. It makes no difference that a file holds them as text.",
        "A number comes before any other text. Other texts compare character by character, and upper and lower case differ.",
        "Blank cells, NA and JSON null are NULL. They match no comparison. Find them with IS NULL. If you switch off “NA is missing”, NA is ordinary text.",
        "In sums and calculations, text that is not a number counts as 0.",
        "TRUE and FALSE after a comparison are the words true and false.",
        "Put text in single quotes: State = 'MS'. Double quotes are for column names with spaces: \"Total Cost\".",
        "rowid is the number of a row in the table.",
    ]
}

extension SQLProblem {
    static let onlyReading = SQLProblem("Only SELECT can be used here. Nothing can be changed.")
}

/// One statement on one state of a file, with a database of its own in memory.
package final class Run {
    final class Connection {
        let table: FileTable
        unowned let run: Run

        init(_ table: FileTable, _ run: Run) {
            self.table = table
            self.run = run
        }
    }

    let receiver: (any ChangeReceiver)?
    /// The columns that an UPDATE sets.
    private(set) var assigned: Set<String> = []
    /// The table that SQLite is being told about.
    private(set) var connecting: Connection?
    private let tables: [FileTable]
    private let isJSON: Bool
    private let memory: MemoryGuard
    private var database: OpaquePointer?
    /// What went wrong inside a function that SQLite called, which can pass on only a number.
    private var failure: (any Error)?
    private var refusal: SQLProblem?
    private var steps = 0

    package init(_ file: EditedFile, naIsText: Bool, memory: MemoryGuard, receiver: (any ChangeReceiver)?) {
        self.receiver = receiver
        self.memory = memory
        isJSON = file.original.kind != .csv
        tables = SQLNames(file.original).tables.enumerated().map { FileTable(file, number: $0, names: $1, naIsText: naIsText) }
    }

    static func from(_ pointer: UnsafeMutableRawPointer) -> Run { Unmanaged.fromOpaque(pointer).takeUnretainedValue() }

    /// - Returns: the rows found, and whether the statement was an UPDATE or DELETE, which finds none.
    package func run(_ sql: String) throws -> (result: QueryResult, isChange: Bool) {
        let prepared = try PreparedSQL(sql, isJSON: isJSON, onlyReads: receiver == nil)
        try Task.checkCancellation()
        defer { close() }
        try open()
        // SQLite first judges the statement as it was typed, so that its messages and the column names do not show the marks.
        let names = try withStatement(prepared.plain) { statement in
            (0 ..< sqlite3_column_count(statement)).map { sqlite3_column_name(statement, $0).map { String(cString: $0) } ?? "" }
        }
        return try withStatement(prepared.marked) { statement in
            var result = QueryResult(columns: names, notes: notes(prepared))
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_ROW:
                    for column in 0 ..< Int32(names.count) {
                        guard sqlite3_column_type(statement, column) != SQLITE_NULL else { result.append(nil); continue }
                        let text = sqlite3_column_text(statement, column)
                        result.append(UnsafeRawBufferPointer(start: text, count: Int(sqlite3_column_bytes(statement, column))))
                    }
                    try result.endRow()
                case SQLITE_DONE:
                    return (result, sqlite3_stmt_readonly(statement) == 0)
                default: throw problem()
                }
            }
        }
    }

    private func notes(_ sql: PreparedSQL) -> [String] {
        let blank = tables.isEmpty || !sql.comparesWithBlank ? nil : "Blank cells are NULL, so a comparison with '' finds nothing. Use IS NULL."
        let na = sql.comparesWithNA && ValueRule.isMissing("NA", naIsText: tables.first?.naIsText ?? false)
            ? "NA is NULL, so a comparison with 'NA' finds nothing. Use IS NULL, or turn off “NA is missing”." : nil
        return [blank, na].compactMap(\.self)
    }

    // MARK: The database

    private func open() throws {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_MEMORY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(":memory:", &database, flags, nil) == SQLITE_OK else { throw problem() }
        let context = Unmanaged.passUnretained(self).toOpaque()
        // Sorting must not write the user's data to a file elsewhere.
        try execute("PRAGMA temp_store = MEMORY")
        sqlite3_limit(database, SQLITE_LIMIT_LENGTH, 100_000_000)
        sqlite3_progress_handler(database, 1000, { context in
            guard let context else { return 1 }
            let run = Run.from(context)
            return run.guarded(run.checkpoint) == SQLITE_OK ? 0 : 1
        }, context)
        let collation = sqlite3_create_collation_v2(database, PreparedSQL.ruleName, SQLITE_UTF8, context, { context, count, one, otherCount, other in
            guard let context, !Run.from(context).isStoppedWhileSorting() else { return 0 }
            let one = UnsafeRawBufferPointer(start: one, count: Int(count)), other = UnsafeRawBufferPointer(start: other, count: Int(otherCount))
            return Int32(clamping: ValueRule.compare(one, other))
        }, nil)
        guard collation == SQLITE_OK, addFunctions(), sqlite3_create_module_v2(database, "devdata", FileTableModule.pointer, context, nil) == SQLITE_OK
        else { throw problem() }
        for table in tables {
            guard table.columns.count <= sqlite3_limit(database, SQLITE_LIMIT_COLUMN, -1) else {
                throw SQLProblem("SQL works with up to 2,000 columns, and “\(table.name)” has \(table.columns.count.formatted()).")
            }
            connecting = Connection(table, self)
            try execute("CREATE VIRTUAL TABLE \(SQLText.name(table.name)) USING devdata")
        }
        connecting = nil
        // From here on only what the authorizer allows.
        sqlite3_set_authorizer(database, { context, action, first, second, _, _ in
            guard let context else { return SQLITE_DENY }
            return Run.from(context).allows(action, first.map { String(cString: $0) } ?? "", second.map { String(cString: $0) } ?? "") ? SQLITE_OK : SQLITE_DENY
        }, context)
    }

    private func close() {
        sqlite3_close_v2(database)
        database = nil
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else { throw problem() }
    }

    private func withStatement<Result>(_ sql: String, _ body: (OpaquePointer?) throws -> Result) throws -> Result {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { throw problem() }
        return try body(statement)
    }

    // MARK: What is allowed

    /// Only reading the file's own tables, and changing them if there is a receiver.
    private func allows(_ action: Int32, _ first: String, _ second: String) -> Bool {
        func isOwn(_ name: String) -> Bool { tables.contains { $0.name.lowercased() == name.lowercased() } }
        switch action {
        case SQLITE_SELECT, SQLITE_RECURSIVE: return true
        case SQLITE_READ:
            if isOwn(first) { return true }
            refusal = SQLProblem("“\(first)” is not a table of this file.")
        case SQLITE_FUNCTION:
            let name = second.lowercased()
            if PreparedSQL.numberFunctions.contains(name) || PreparedSQL.textFunctions.contains(name) { return true }
            refusal = SQLProblem("The function \(second) is not available.")
        case SQLITE_UPDATE where isOwn(first), SQLITE_DELETE where isOwn(first):
            if receiver != nil {
                if action == SQLITE_UPDATE { assigned.insert(second.lowercased()) }
                return true
            }
            refusal = .onlyReading
        default: refusal = SQLProblem("Only SELECT, UPDATE and DELETE on the tables of this file can be used here.")
        }
        return false
    }

    // MARK: Stopping

    /// Runs Swift code that SQLite has called, and keeps an error for later.
    func guarded(_ body: () throws -> Void) -> Int32 {
        do { try body(); return SQLITE_OK } catch {
            failure = failure ?? error
            return SQLITE_ERROR
        }
    }

    func checkpoint() throws {
        try Task.checkCancellation()
        steps += 1
        // Asking for the free memory takes longer than the steps in between.
        if steps & 0xFF == 0 { try memory.checkpoint() }
    }

    /// SQLite does not look at its progress handler while it sorts. With all values equal the sorting ends soon, and then the statement stops.
    private func isStoppedWhileSorting() -> Bool {
        if failure != nil { return true }
        steps += 1
        guard steps & 0x3FFF == 0, guarded({ try Task.checkCancellation(); try memory.checkpoint() }) != SQLITE_OK else { return false }
        sqlite3_interrupt(database)
        return true
    }

    private func problem() -> any Error {
        if let failure { return failure }
        if let refusal { return refusal }
        let message = database.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "SQLite could not be started."
        return SQLProblem(message.hasPrefix("no such column") ? "\(message). Text needs single quotes, such as 'MS'." : message)
    }

    // MARK: Functions that compare

    /// SQLite's own versions of these compare a number held as text with a number by their kind, not by the rule.
    private func addFunctions() -> Bool {
        typealias Function = @convention(c) (OpaquePointer?, Int32, UnsafeMutablePointer<OpaquePointer?>?) -> Void
        func add(_ name: String, _ count: Int32, _ function: @escaping Function) -> Bool {
            sqlite3_create_function_v2(database, name, count, SQLITE_UTF8 | SQLITE_DETERMINISTIC, nil, function, nil, nil, nil) == SQLITE_OK
        }
        // With two or more values. With one, `max` and `min` look at all rows, and SQLite would no longer find those if every number of values were taken.
        let isAdded = (2 ... sqlite3_limit(database, SQLITE_LIMIT_FUNCTION_ARG, -1)).allSatisfy { count in
            add("max", count) { SQLText.pick($0, $1, $2, sign: 1) } && add("min", count) { SQLText.pick($0, $1, $2, sign: -1) }
        }
        return isAdded && add("nullif", 2) { context, _, values in
            guard let values else { return }
            if let one = SQLText.bytes(values[0]), let other = SQLText.bytes(values[1]),
               ValueRule.compare(one, other) == 0 { sqlite3_result_null(context) } else
            {
                sqlite3_result_value(context, values[0])
            }
        }
    }
}

/// Texts on their way to SQLite and back.
enum SQLText {
    /// SQLite makes its own copy.
    private static let copies = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    static func name(_ name: String) -> String { "\"" + name.split(separator: "\"", omittingEmptySubsequences: false).joined(separator: "\"\"") + "\"" }

    static func result(_ context: OpaquePointer?, _ text: UnsafeBufferPointer<UInt8>) {
        text.withMemoryRebound(to: CChar.self) { sqlite3_result_text64(context, $0.baseAddress, UInt64($0.count), copies, UInt8(SQLITE_UTF8)) }
    }

    /// A value as text, valid until SQLite is called again. Nil for NULL.
    static func bytes(_ value: OpaquePointer?) -> UnsafeRawBufferPointer? {
        guard sqlite3_value_type(value) != SQLITE_NULL, let text = sqlite3_value_text(value) else { return nil }
        return UnsafeRawBufferPointer(start: text, count: Int(sqlite3_value_bytes(value)))
    }

    /// The largest or smallest value, or NULL if one of them is NULL, as in SQLite.
    static func pick(_ context: OpaquePointer?, _ count: Int32, _ values: UnsafeMutablePointer<OpaquePointer?>?, sign: Int) {
        guard let values, count > 0 else { return }
        var best = values[0]
        for index in 0 ..< Int(count) {
            guard let new = bytes(values[index]), let old = bytes(best) else { sqlite3_result_null(context); return }
            if ValueRule.compare(new, old) * sign > 0 { best = values[index] }
        }
        sqlite3_result_value(context, best)
    }

    /// What an UPDATE writes. Nil for NULL.
    static func storable(_ value: OpaquePointer?) throws(EditProblem) -> String? {
        let type = sqlite3_value_type(value)
        if type == SQLITE_BLOB { throw .notStorable("The result is not a text.") }
        guard let bytes = bytes(value) else { return nil }
        guard let text = String(validating: bytes, as: UTF8.self), !text.utf8.contains(0) else { throw .notStorable("The result is not a text.") }
        if type == SQLITE_FLOAT, !sqlite3_value_double(value).isFinite { throw .notStorable("The result is an infinite number.") }
        return text
    }
}
