/// Why a value cannot be changed as asked. The value stays as it was.
public enum EditProblem: Error, Equatable, Sendable {
    case notEncodable(character: String, encoding: TextEncoding)
    case notANumber(String)
    case notTrueOrFalse(String)
    case isNull
    case isContainer
    case isMissing
    case rowsAreFixed

    public var message: String {
        switch self {
        case let .notEncodable(character, encoding): "“\(character)” cannot be written in this file, because its encoding is \(encoding.rawValue)."
        case let .notANumber(text): "“\(text)” is not a number, and this value is one."
        case let .notTrueOrFalse(text): "“\(text)” is neither true nor false, and this value is one of them."
        case .isNull: "This value is null. Giving it another type is not possible here."
        case .isContainer: "This value holds other values. Change those instead."
        case .isMissing: "This row has no value with this name. Adding one is not possible here."
        case .rowsAreFixed: "Rows can be added and deleted in CSV files only."
        }
    }
}

/// One row, whatever its place in the table is now. Rows of the opened file count from 0, added rows from -1 downwards.
public struct RowID: Hashable, Sendable {
    let number: Int

    init(original row: Int) { number = row }
    init(added index: Int) { number = -1 - index }

    var original: Int? { number >= 0 ? number : nil }
    var added: Int? { number < 0 ? -1 - number : nil }
    public var isAdded: Bool { number < 0 }
}

/// An opened file and everything that was changed in it since. The opened file itself never changes.
public struct EditedFile: Sendable {
    public struct Edit: Sendable {
        public let old: String
        public let new: String
        /// What replaces the value's bytes in the file.
        let bytes: [UInt8]
    }

    struct AddedRow: Sendable, Codable, Equatable {
        /// The row of the opened file that it comes after, or -1 for the header.
        let after: Int
        var cells: [String]
    }

    /// One reversible change. Undo applies the opposite one.
    enum Change: Sendable {
        case value(ValueID, old: Edit?, new: Edit?)
        case addedCell(RowID, column: Int, old: String, new: String)
        /// Rows that disappear or come back. Adding a row is the opposite of deleting it.
        case rows([RowID], areDeleted: Bool)

        var opposite: Change {
            switch self {
            case let .value(id, old, new): .value(id, old: new, new: old)
            case let .addedCell(row, column, old, new): .addedCell(row, column: column, old: new, new: old)
            case let .rows(rows, areDeleted): .rows(rows, areDeleted: !areDeleted)
            }
        }
    }

    public let original: DataFile
    public private(set) var edits: [ValueID: Edit] = [:]
    /// Rows that are not in the table now, original and added ones.
    private(set) var deleted: Set<RowID> = []
    /// Every row that was ever added. One that is undone stays here and is in `deleted`, so numbers never change.
    private(set) var added: [AddedRow] = []
    /// The added rows after each original row, in order.
    private(set) var addedAfter: [Int: [RowID]] = [:]
    /// The rows in order, or nil while they are those of the opened file.
    private var order: [RowID]?

    public init(_ original: DataFile) { self.original = original }

    // MARK: The table as it is now

    public var rowCount: Int { order?.count ?? original.rowCount }
    public var columnCount: Int { original.columnCount }
    public func row(at position: Int) -> RowID { order?[position] ?? RowID(original: position) }
    public func isPresent(_ row: RowID) -> Bool { !deleted.contains(row) && (row.added.map { $0 < added.count } ?? true) }

    /// Rows of JSON files need a rule for names and types first, so only CSV files can get or lose rows.
    public var canChangeRows: Bool { original.kind == .csv }

    public func string(_ id: ValueID) -> String { edits[id]?.new ?? original.string(id) }

    /// A cell's exact text, or nil if a JSON row does not have this name.
    public func text(_ row: RowID, column: Int) -> String? {
        if let index = row.added { return added[index].cells[column] }
        return original.value(row: row.number, column: column).map(string)
    }

    /// The start of a cell's text on one line, for the grid.
    public func preview(_ row: RowID, column: Int, limit: Int = 200) -> String? {
        if let index = row.added { return DataFile.preview(added[index].cells[column], limit: limit) }
        guard !edits.isEmpty else { return original.preview(row: row.number, column: column, limit: limit) }
        guard let id = original.value(row: row.number, column: column) else { return nil }
        return edits[id].map { DataFile.preview($0.new, limit: limit) } ?? original.preview(id, limit: limit)
    }

    // MARK: Changes

    /// Changes one value. A number stays a number and text stays text. Going back to the original text removes the edit.
    public mutating func set(_ id: ValueID, to new: String) throws(EditProblem) {
        if let change = try change(id, to: new) { apply(change) }
    }

    /// The change that sets a cell, or nil if it already has this text.
    func change(_ row: RowID, column: Int, to new: String) throws(EditProblem) -> Change? {
        if let index = row.added {
            let old = added[index].cells[column]
            guard ExactText(new) != ExactText(old) else { return nil }
            _ = try original.encoded(new)
            return .addedCell(row, column: column, old: old, new: new)
        }
        guard let id = original.value(row: row.number, column: column) else { throw .isMissing }
        return try change(id, to: new)
    }

    private func change(_ id: ValueID, to new: String) throws(EditProblem) -> Change? {
        guard ExactText(new) != ExactText(string(id)) else { return nil }
        let old = original.string(id)
        guard ExactText(new) != ExactText(old) else { return .value(id, old: edits[id], new: nil) }
        return try .value(id, old: edits[id], new: Edit(old: old, new: new, bytes: original.encoded(original.fileText(id, for: new))))
    }

    /// Why a cell cannot be changed at all, to say so before anything is typed.
    public func problemEditing(_ row: RowID, column: Int) -> EditProblem? {
        guard let number = row.original else { return nil }
        guard let id = original.value(row: number, column: column) else { return .isMissing }
        guard case let .json(index, _) = original.content else { return nil }
        return switch index.kind(id.number, in: original.text) {
        case .null: .isNull
        case .object, .array: .isContainer
        case .string, .number, .bool: nil
        }
    }

    mutating func apply(_ change: Change) {
        switch change {
        case let .value(id, _, new): edits[id] = new
        case let .addedCell(row, column, _, new): if let index = row.added { added[index].cells[column] = new }
        case let .rows(rows, areDeleted):
            if areDeleted { deleted.formUnion(rows) } else { deleted.subtract(rows) }
            updateOrder()
        }
    }

    /// Prepares an empty row after another one, or after the header. It appears when the returned change is applied.
    mutating func prepareRow(after previous: RowID?) throws(EditProblem) -> (row: RowID, change: Change) {
        guard canChangeRows else { throw .rowsAreFixed }
        let row = RowID(added: added.count)
        let anchor = previous?.added.map { added[$0].after } ?? previous?.number ?? -1
        added.append(AddedRow(after: anchor, cells: Array(repeating: "", count: columnCount)))
        let place = previous.flatMap { addedAfter[anchor]?.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        addedAfter[anchor, default: []].insert(row, at: place)
        deleted.insert(row)
        return (row, .rows([row], areDeleted: false))
    }

    private mutating func updateOrder() {
        guard !deleted.isEmpty || !added.isEmpty else { order = nil; return }
        var rows: [RowID] = []
        rows.reserveCapacity(original.rowCount + added.count)
        func append(after row: Int) { if let list = addedAfter[row] { rows += list.filter { !deleted.contains($0) } } }
        append(after: -1)
        for number in 0 ..< original.rowCount {
            let row = RowID(original: number)
            if !deleted.contains(row) { rows.append(row) }
            if !addedAfter.isEmpty { append(after: number) }
        }
        order = rows
    }

    // MARK: Keeping unsaved changes

    /// Everything that was changed, without the opened file.
    struct Record: Codable, Sendable {
        var values: [Int: String]
        var deleted: [Int]
        var added: [AddedRow]
        var addedAfter: [Int: [Int]]
    }

    var record: Record {
        Record(
            values: Dictionary(uniqueKeysWithValues: edits.map { ($0.key.number, $0.value.new) }), deleted: deleted.map(\.number),
            added: added, addedAfter: addedAfter.mapValues { $0.map(\.number) },
        )
    }

    /// Repeats recorded changes on the same opened file. Throws if they do not fit it.
    init(_ original: DataFile, repeating record: Record) throws {
        self.init(original)
        let rows = -1 ..< original.rowCount
        let listed = record.addedAfter.flatMap { after, numbers in numbers.map { (after: after, number: $0) } }
        let fits = record.values.keys.allSatisfy { (0 ..< original.valueCount).contains($0) }
            && record.deleted.allSatisfy { $0 >= -record.added.count && $0 < original.rowCount }
            && record.added.allSatisfy { rows.contains($0.after) && $0.cells.count == columnCount }
            && Set(listed.map(\.number)) == Set(record.added.indices.map { -1 - $0 }) && listed.count == record.added.count
            && listed.allSatisfy { record.added[-1 - $0.number].after == $0.after }
            && (canChangeRows || (record.added.isEmpty && record.deleted.isEmpty))
        guard fits else { throw RecordProblem.doesNotFit }
        for (number, text) in record.values { try set(ValueID(number: number), to: text) }
        for text in record.added.flatMap(\.cells) { _ = try original.encoded(text) }
        added = record.added
        addedAfter = record.addedAfter.mapValues { $0.map { RowID(added: -1 - $0) } }
        deleted = Set(record.deleted.map { $0 >= 0 ? RowID(original: $0) : RowID(added: -1 - $0) })
        updateOrder()
    }
}

/// Unsaved changes that belong to other content than the file they are kept with.
enum RecordProblem: Error { case doesNotFit }

extension DataFile {
    func encoded(_ text: String) throws(EditProblem) -> [UInt8] {
        switch encoding.encode(text) {
        case let .success(bytes): bytes
        case let .failure(problem): throw .notEncodable(character: String(problem.scalar), encoding: encoding)
        }
    }

    /// A new value as it is written in the file, with quotes and escapes.
    fileprivate func fileText(_ id: ValueID, for new: String) throws(EditProblem) -> String {
        switch content {
        case let .csv(index):
            return index.fieldText(for: new, wasQuoted: startsWithQuote(id))
        case let .json(index, _):
            switch index.kind(id.number, in: text) {
            case .string: return JSONIndex.literal(new)
            case .number:
                guard JSONIndex.isNumber(new) else { throw .notANumber(new) }
                return new
            case .bool:
                guard new == "true" || new == "false" else { throw .notTrueOrFalse(new) }
                return new
            case .null: throw .isNull
            case .object, .array: throw .isContainer
            }
        }
    }

    private func startsWithQuote(_ id: ValueID) -> Bool {
        let range = range(of: id)
        return !range.isEmpty && text[range.lowerBound] == ASCII.quote
    }
}
