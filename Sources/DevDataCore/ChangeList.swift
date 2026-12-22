/// The differences between two states of one opened file, in the order of its rows. Texts are made only when asked for.
public struct ChangeList: Sendable {
    public enum Kind: Sendable { case changed, added, deleted }

    public struct Item: Sendable, Equatable {
        public let kind: Kind
        /// The row's number in the opened file. Nil for a row that was added.
        public let row: Int?
        /// Nil for a whole row.
        public let column: String?
        public let old: String?
        public let new: String?
        /// The list inside a JSON file, if there are several.
        public var table: String?
        /// What the user should know besides: a changed type, or comments that go with a deleted row.
        public var note: String?
        /// A JSON value that is in no row of a table. `column` is the way to it.
        public var isOutsideRows = false
    }

    private enum Difference: Sendable {
        case value(ValueID)
        case addedCell(RowID, column: Int)
        case added(RowID)
        case deleted(RowID)
    }

    private struct Found {
        /// Table, row, and place in the row.
        let place: (Int, Int, Int)
        let difference: Difference
    }

    private let old: EditedFile
    private let new: EditedFile
    private let differences: [Difference]

    /// - Parameter old: an earlier state of the same editing session as `new`.
    public init(from old: EditedFile, to new: EditedFile) {
        self.old = old
        self.new = new
        let file = new.original
        var found: [Found] = []
        for id in Set(old.edits.keys).union(new.edits.keys) where old.type(of: id) != new.type(of: id) || !old.string(id).isSameText(as: new.string(id)) {
            let row = file.row(of: id)
            // A row that is there in only one of the two is listed as a whole.
            if let row, !old.isPresent(row) || !new.isPresent(row) { continue }
            // A name that the row did not have comes after those it has.
            found.append(Found(place: (row?.table ?? 0, row?.number ?? -1, id.number < 0 ? file.valueCount - id.number : id.number), difference: .value(id)))
        }
        for row in old.deleted.symmetricDifference(new.deleted) where !row.isAdded {
            found.append(Found(place: (row.table, row.number, 0), difference: new.isPresent(row) ? .added(row) : .deleted(row)))
        }
        for (index, added) in new.added.enumerated() {
            let row = RowID(added: index)
            // After all values of the row before.
            let order = Int.max / 2 + (new.addedAfter[added.after]?.firstIndex(of: row) ?? 0)
            switch (old.isPresent(row), new.isPresent(row)) {
            case (false, true): found.append(Found(place: (0, added.after, order), difference: .added(row)))
            case (true, false): found.append(Found(place: (0, added.after, order), difference: .deleted(row)))
            case (true, true):
                for column in added.cells.indices where !old.added[index][column].isSame(as: added[column]) {
                    found.append(Found(place: (0, added.after, order), difference: .addedCell(row, column: column)))
                }
            case (false, false): break
            }
        }
        differences = found.sorted { $0.place < $1.place }.map(\.difference)
    }

    public var count: Int { differences.count }

    /// How many values become another type, such as text instead of a number.
    public var typeChangeCount: Int {
        differences.count { if case let .value(id) = $0 { typeNote(id) != nil } else { false } }
    }

    public subscript(index: Int) -> Item {
        let file = new.original
        switch differences[index] {
        case let .value(id):
            let row = file.row(of: id)
            return Item(
                kind: .changed, row: row.map { $0.number + 1 }, column: file.columnName(of: id) ?? file.path(of: id),
                old: old.type(of: id) == .missing ? nil : old.string(id), new: new.type(of: id) == .missing ? nil : new.string(id),
                table: row.flatMap(tableName), note: typeNote(id), isOutsideRows: row == nil && file.kind != .csv,
            )
        case let .addedCell(row, column):
            return Item(kind: .changed, row: nil, column: file.columns[column], old: old.text(row, column: column), new: new.text(row, column: column))
        case let .added(row):
            return Item(kind: .added, row: number(row), column: nil, old: nil, new: Self.summary(row, in: new), table: tableName(row))
        case let .deleted(row):
            let comments = file.comments(of: row).joined(separator: " ")
            return Item(
                kind: .deleted, row: number(row), column: nil, old: Self.summary(row, in: old), new: nil,
                table: tableName(row), note: comments.isEmpty ? nil : "With comment: \(comments)",
            )
        }
    }

    private func number(_ row: RowID) -> Int? { row.original.map { $0 + 1 } }
    private func tableName(_ row: RowID) -> String? { new.original.tableCount > 1 ? new.original.tableName(row.table) : nil }

    private func typeNote(_ id: ValueID) -> String? {
        let before = old.type(of: id), after = new.type(of: id)
        return before == after ? nil : "\(before.name) → \(after.name)"
    }

    private static func summary(_ row: RowID, in file: EditedFile) -> String {
        (0 ..< file.original.columnCount(of: row.table)).map { file.text(row, column: $0) ?? "" }.joined(separator: " · ")
    }
}
