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
    }

    private enum Difference: Sendable {
        case value(ValueID)
        case addedCell(RowID, column: Int)
        case added(RowID)
        case deleted(RowID)
    }

    private let old: EditedFile
    private let new: EditedFile
    private let differences: [Difference]

    /// - Parameter old: an earlier state of the same editing session as `new`.
    public init(from old: EditedFile, to new: EditedFile) {
        self.old = old
        self.new = new
        let file = new.original
        var found: [(row: Int, order: Int, difference: Difference)] = []
        for id in Set(old.edits.keys).union(new.edits.keys) where ExactText(old.string(id)) != ExactText(new.string(id)) {
            let row = file.row(of: id)
            // A row that is there in only one of the two is listed as a whole.
            if let row, !old.isPresent(RowID(original: row)) || !new.isPresent(RowID(original: row)) { continue }
            found.append((row ?? -1, id.number, .value(id)))
        }
        for row in old.deleted.symmetricDifference(new.deleted) where !row.isAdded {
            found.append((row.number, 0, new.isPresent(row) ? .added(row) : .deleted(row)))
        }
        for (index, added) in new.added.enumerated() {
            let row = RowID(added: index)
            // After all values of the row before.
            let order = Int.max / 2 + (new.addedAfter[added.after]?.firstIndex(of: row) ?? 0)
            switch (old.isPresent(row), new.isPresent(row)) {
            case (false, true): found.append((added.after, order, .added(row)))
            case (true, false): found.append((added.after, order, .deleted(row)))
            case (true, true):
                for column in added.cells.indices where ExactText(old.added[index].cells[column]) != ExactText(added.cells[column]) {
                    found.append((added.after, order, .addedCell(row, column: column)))
                }
            case (false, false): break
            }
        }
        differences = found.sorted { ($0.row, $0.order) < ($1.row, $1.order) }.map(\.difference)
    }

    public var count: Int { differences.count }

    public subscript(index: Int) -> Item {
        switch differences[index] {
        case let .value(id):
            Item(
                kind: .changed,
                row: new.original.row(of: id).map { $0 + 1 },
                column: new.original.columnName(of: id),
                old: old.string(id),
                new: new.string(id),
            )
        case let .addedCell(row, column):
            Item(kind: .changed, row: nil, column: new.original.columns[column], old: old.text(row, column: column), new: new.text(row, column: column))
        case let .added(row): Item(kind: .added, row: row.original.map { $0 + 1 }, column: nil, old: nil, new: Self.summary(row, in: new))
        case let .deleted(row): Item(kind: .deleted, row: row.original.map { $0 + 1 }, column: nil, old: Self.summary(row, in: old), new: nil)
        }
    }

    private static func summary(_ row: RowID, in file: EditedFile) -> String {
        (0 ..< file.columnCount).map { file.text(row, column: $0) ?? "" }.joined(separator: " · ")
    }
}
