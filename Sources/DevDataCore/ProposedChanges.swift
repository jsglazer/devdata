/// What an UPDATE or DELETE would do, computed on a copy. The preview shows this, and applying it makes these same changes.
public struct ProposedChanges: Sendable {
    /// Where the session was when they were computed.
    let state: Int
    let changes: [EditedFile.Change]
    /// Rows that the statement found, also those that already have the new values.
    public let matchedRows: Int
    /// Every change, in the order of the file.
    public let list: ChangeList

    public var isEmpty: Bool { changes.isEmpty }
}

/// Collects the changes of one SQL statement on a working copy of the table.
package struct ChangeCollector {
    /// The type that the values of a column have, for filling in a null or missing one.
    private enum ColumnType { case one(ValueType), mixed }

    private let start: EditSession.Snapshot
    private var working: EditedFile
    private var values: [EditedFile.Change] = []
    private var deleted: [RowID] = []
    private var matched: Set<RowID> = []
    private var columnTypes: [Int: [Int: ColumnType]] = [:]

    package init(_ start: EditSession.Snapshot) {
        self.start = start
        working = start.file
    }

    /// A row that the statement found but that needs no change.
    package mutating func find(_ row: RowID) { matched.insert(row) }
    package mutating func delete(_ row: RowID) { deleted.append(row); matched.insert(row) }

    package mutating func update(_ row: RowID, column: Int, to new: String?) throws(EditProblem) {
        matched.insert(row)
        let change = if row.isAdded || working.original.kind == .csv {
            try working.change(row, column: column, to: new ?? "")
        } else {
            try jsonChange(row, column: column, to: new)
        }
        guard let change else { return }
        working.apply(change)
        values.append(change)
    }

    /// A number stays a number if the new value is one, and text stays text. Everything else changes the type, and the preview says so.
    private mutating func jsonChange(_ row: RowID, column: Int, to new: String?) throws(EditProblem) -> EditedFile.Change? {
        let file = working.original, id = file.cell(row, column: column), type = working.type(of: id)
        if type == .container {
            if let new, new.isSameText(as: working.string(id)) { return nil }
            throw .isContainer
        }
        guard let new else { return type == .missing ? nil : try working.change(id, to: "null", as: .null) }
        // The second of two equal names cannot be added to a row that has not even the first.
        if type == .missing, !file.canFill(column: column, of: row.table) { throw .isMissing }
        let wanted: ValueType? = switch type {
        case .null, .missing: if case let .one(type) = columnType(column, of: row.table) { type } else { nil }
        default: type
        }
        let isNumber = JSONIndex.isNumber(new), isTruth = new == "true" || new == "false"
        let newType: ValueType = switch wanted {
        case .text: .text
        case .truth where isTruth: .truth
        default: isNumber ? .number : isTruth && wanted == nil ? .truth : .text
        }
        return try working.change(id, to: new, as: newType)
    }

    private mutating func columnType(_ column: Int, of table: Int) -> ColumnType {
        if let known = columnTypes[table]?[column] { return known }
        var found: ValueType?, result: ColumnType?
        for row in start.file.rows(of: table) {
            let type = start.file.type(of: start.file.original.cell(row, column: column))
            guard type != .null, type != .missing else { continue }
            if let found, found != type { result = .mixed; break }
            found = type
        }
        let type = result ?? (found.map { $0 == .container ? .mixed : .one($0) } ?? .mixed)
        columnTypes[table, default: [:]][column] = type
        return type
    }

    package consuming func finish() -> ProposedChanges {
        var changes = values
        if !deleted.isEmpty {
            let change = EditedFile.Change.rows(deleted, areDeleted: true)
            working.apply(change)
            changes.append(change)
        }
        return ProposedChanges(state: start.state, changes: changes, matchedRows: matched.count, list: ChangeList(from: start.file, to: working))
    }
}

private extension DataFile {
    func canFill(column: Int, of table: Int) -> Bool {
        if case let .json(_, tables) = content { tables[table].columns[column].occurrence == 0 } else { false }
    }
}
