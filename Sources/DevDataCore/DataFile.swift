/// An opened file: its original bytes and where the values are. It never changes, so it can be used from any thread.
public struct DataFile: Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case csv, json, jsonc

        /// From a file name. Nil for anything DevData does not open.
        public init?(fileName: String) {
            guard let dot = fileName.lastIndex(of: ".") else { return nil }
            self.init(rawValue: fileName[fileName.index(after: dot)...].lowercased())
        }
    }

    /// How the file is read. Encoding and separator are found from the content unless the user chose them.
    public struct Options: Sendable, Equatable {
        public var kind: Kind
        public var encoding: TextEncoding?
        public var separator: Separator?

        public init(kind: Kind, encoding: TextEncoding? = nil, separator: Separator? = nil) {
            self.kind = kind
            self.encoding = encoding
            self.separator = separator
        }
    }

    enum Content: Sendable {
        case csv(CSVIndex)
        case json(JSONIndex, [JSONTable])
    }

    /// Positions are kept in 32 bits.
    static let largestSize = Int(UInt32.max) - 1

    public let kind: Kind
    let text: SourceText
    let content: Content

    public init(bytes: [UInt8], options: Options, memory: MemoryGuard = .unlimited) throws {
        guard bytes.count <= Self.largestSize else { throw OpenProblem.tooLarge(bytes: bytes.count) }
        let encoding = try options.encoding ?? TextEncoding.detect(bytes)
        let text = try SourceText(bytes: bytes, encoding: encoding)
        guard text.count > 0 else { throw OpenProblem.empty }
        try memory.checkpoint()
        switch options.kind {
        case .csv:
            content = try .csv(CSVIndex.read(text, separator: options.separator, memory: memory))
        case .json, .jsonc:
            let index = try JSONIndex.read(text, allowsComments: options.kind == .jsonc, memory: memory)
            content = try .json(index, JSONTable.all(in: index, text: text, memory: memory))
        }
        kind = options.kind
        self.text = text
    }

    public var bytes: [UInt8] { text.bytes }
    public var encoding: TextEncoding { text.encoding }
    public var hasByteOrderMark: Bool { text.hasByteOrderMark }

    /// Whether two values are the same opened file in memory. Does not compare content.
    public func isSameFile(as other: DataFile) -> Bool {
        text.bytes.withUnsafeBufferPointer { mine in other.text.bytes.withUnsafeBufferPointer { mine.baseAddress == $0.baseAddress && mine.count == $0.count } }
    }

    /// Nil for JSON.
    public var separator: Separator? {
        if case let .csv(index) = content { index.separator } else { nil }
    }

    /// The choices that read this file the same way again.
    var options: Options { Options(kind: kind, encoding: encoding, separator: separator) }

    // MARK: The tables

    /// False for JSON without a list of objects, which the grid cannot show.
    public var hasTable: Bool { tableCount > 0 }

    /// A CSV file is one table. A JSON file can have several, and the grid shows the first.
    package var tableCount: Int {
        if case let .json(_, tables) = content { tables.count } else { 1 }
    }

    /// The name of a list inside the outermost JSON object. Nil if the table is the whole file.
    package func tableName(_ table: Int) -> String? {
        if case let .json(_, tables) = content { tables[table].name } else { nil }
    }

    public var columns: [String] { hasTable ? columns(of: 0) : [] }
    public var rowCount: Int { hasTable ? rowCount(of: 0) : 0 }
    public var columnCount: Int { hasTable ? columnCount(of: 0) : 0 }

    package func columns(of table: Int) -> [String] {
        switch content {
        case let .csv(index): (0 ..< index.columnCount).map { csvText(index, record: 0, column: $0) }
        case let .json(_, tables): tables[table].columns.map(\.title)
        }
    }

    package func rowCount(of table: Int) -> Int {
        switch content {
        case let .csv(index): index.recordCount - 1
        case let .json(_, tables): tables[table].rows.count
        }
    }

    package func columnCount(of table: Int) -> Int {
        switch content {
        case let .csv(index): index.columnCount
        case let .json(_, tables): tables[table].columns.count
        }
    }

    /// The row of a value in a CSV file, where -1 is the header. Nil in JSON.
    func csvRow(of id: ValueID) -> Int? {
        if case let .csv(index) = content { id.number / index.columnCount - 1 } else { nil }
    }

    /// The row a value is in, or nil if it is in none.
    func row(of id: ValueID) -> RowID? {
        switch content {
        case let .csv(index):
            let row = id.number / index.columnCount - 1
            return row >= 0 ? RowID(original: row) : nil
        case let .json(index, tables):
            if let place = missingPlace(id) { return place.row }
            for (table, rows) in tables.map(\.rows).enumerated() {
                // The last row that starts at or before the value.
                var low = 0, high = rows.count
                while low < high {
                    let middle = (low + high) / 2
                    if Int(rows[middle]) <= id.number { low = middle + 1 } else { high = middle }
                }
                if low > 0, id.number < Int(index.nodes[Int(rows[low - 1])].next) { return RowID(original: low - 1, table: table) }
            }
            return nil
        }
    }

    func columnName(of id: ValueID) -> String? {
        if case let .csv(index) = content { return csvText(index, record: 0, column: id.number % index.columnCount) }
        if let place = missingPlace(id) { return columns(of: place.row.table)[place.column] }
        guard let row = row(of: id) else { return nil }
        return (0 ..< columnCount(of: row.table)).first { value(row, column: $0) == id }.map { columns(of: row.table)[$0] }
    }

    /// The value in a cell, or nil if a JSON row does not have this name.
    public func value(row: Int, column: Int) -> ValueID? { value(RowID(original: row), column: column) }

    func value(_ row: RowID, column: Int) -> ValueID? {
        switch content {
        case let .csv(index): ValueID(number: (row.number + 1) * index.columnCount + column)
        case let .json(index, tables):
            tables.indices.contains(row.table) ? tables[row.table].node(row: row.number, column: column, index: index, text: text).map(ValueID.init) : nil
        }
    }

    // MARK: Values that a JSON row does not have

    /// The value in a cell. If a JSON row does not have this name, a number below zero that stands for that place.
    func cell(_ row: RowID, column: Int) -> ValueID {
        value(row, column: column)
            ?? ValueID(number: -1 - (0 ..< row.table).reduce(0) { $0 + cellCount(of: $1) } - row.number * columnCount(of: row.table) - column)
    }

    func missingPlace(_ id: ValueID) -> (row: RowID, column: Int)? {
        guard id.number < 0 else { return nil }
        var number = -1 - id.number
        for table in 0 ..< tableCount {
            let count = cellCount(of: table), columns = columnCount(of: table)
            if number < count { return (RowID(original: number / columns, table: table), number % columns) }
            number -= count
        }
        return nil
    }

    private func cellCount(of table: Int) -> Int { rowCount(of: table) * columnCount(of: table) }

    /// What a value is in the file.
    func type(of id: ValueID) -> ValueType {
        guard case let .json(index, _) = content else { return .field }
        guard id.number >= 0 else { return .missing }
        return switch index.kind(id.number, in: text) {
        case .string: .text
        case .number: .number
        case .bool: .truth
        case .null: .null
        case .object, .array: .container
        }
    }

    /// The start of a cell's text on one line, for the grid. Reads only as much of the file as is shown.
    public func preview(row: Int, column: Int, limit: Int = 200) -> String? {
        value(row: row, column: column).map { preview($0, limit: limit) }
    }

    func preview(_ id: ValueID, limit: Int) -> String {
        let range = range(of: id)
        guard range.count > limit else { return Self.oneLine(string(id)) }
        let isQuoted = text[range.lowerBound] == ASCII.quote
        return Self.oneLine(text.prefix(range.lowerBound + (isQuoted ? 1 : 0) ..< range.upperBound, limit: limit) + "…")
    }

    /// The same for a text that is not in the file.
    package static func preview(_ text: String, limit: Int) -> String {
        text.utf8.count > limit ? oneLine(String(text.unicodeScalars.prefix(limit)) + "…") : oneLine(text)
    }

    private static func oneLine(_ text: String) -> String {
        guard text.utf8.contains(where: { $0 < 0x20 }) else { return text }
        return String(String.UnicodeScalarView(text.unicodeScalars.map { $0.value < 0x20 ? " " : $0 }))
    }

    // MARK: Single values

    var valueCount: Int {
        switch content {
        case let .csv(index): index.fieldStarts.count
        case let .json(index, _): index.nodes.count
        }
    }

    /// Where a value is, in code units, with its quotes.
    func range(of id: ValueID) -> Range<Int> {
        switch content {
        case let .csv(index): index.range(record: id.number / index.columnCount, column: id.number % index.columnCount)
        case let .json(index, _): index.range(id.number)
        }
    }

    /// A value's exact text. JSON strings are shown without quotes and escapes, everything else as it is written in the file.
    public func string(_ id: ValueID) -> String {
        guard id.number >= 0 else { return "" }
        switch content {
        case let .csv(index):
            return csvText(index, record: id.number / index.columnCount, column: id.number % index.columnCount)
        case let .json(index, _):
            let raw = text.string(index.range(id.number)) ?? ""
            return index.kind(id.number, in: text) == .string ? JSONIndex.unescaped(raw) ?? raw : raw
        }
    }

    private func csvText(_ index: CSVIndex, record: Int, column: Int) -> String {
        text.string(index.range(record: record, column: column)).flatMap(CSVIndex.unquoted) ?? ""
    }
}

/// What a value is. A field of a CSV file has no type of its own.
public enum ValueType: String, Sendable, Codable {
    case field, text, number, truth, null, missing, container

    /// For the user.
    var name: String {
        switch self {
        case .truth: "true/false"
        case .container: "object or list"
        default: rawValue
        }
    }
}

/// One value of one opened file: a field of a CSV file or a value of a JSON file.
public struct ValueID: Hashable, Sendable {
    let number: Int
}
