/// Why cells cannot be changed as asked. All of them stay as they were.
public struct CellsProblem: Error, Equatable, Sendable {
    public let row: RowID
    public let column: Int
    public let problem: EditProblem
}

/// Changes to many cells at once. Each is one step for undo, and either all cells are changed or none.
public extension EditSession {
    /// Pastes texts. The rules are those of typing, but a blank or nil takes a number or true and false away.
    /// - Parameter text: what the cell gets, by its place in `rows` and its column. Nil empties it.
    mutating func setCells(of rows: [RowID], columns: Range<Int>, to text: (_ row: Int, _ column: Int) -> String?) throws(CellsProblem) {
        try changeCells(of: rows, columns: columns) { (text($0, $1), nil) }
    }

    /// Empties cells. In JSON they become null, and a name that the row did not have in the file goes away again.
    mutating func clearCells(of rows: [RowID], columns: Range<Int>) throws(CellsProblem) {
        try setCells(of: rows, columns: columns) { _, _ in nil }
    }

    /// Copies the cells of one row into other rows.
    mutating func fillDown(from source: RowID, to rows: [RowID], columns: Range<Int>) throws(CellsProblem) {
        let file = current
        for column in columns where file.type(source, column: column) == .container {
            throw CellsProblem(row: source, column: column, problem: .isContainer)
        }
        try changeCells(of: rows, columns: columns) { (file.textOrNull(source, column: $1), file.type(source, column: $1)) }
    }

    /// Copies the cells of one column into other columns.
    mutating func fillRight(from source: Int, to columns: Range<Int>, of rows: [RowID]) throws(CellsProblem) {
        let file = current
        for row in rows where file.type(row, column: source) == .container { throw CellsProblem(row: row, column: source, problem: .isContainer) }
        try changeCells(of: rows, columns: columns) { index, _ in (file.textOrNull(rows[index], column: source), nil) }
    }

    /// - Parameter new: the text of a cell, and what a null or missing value becomes with it. Without a type the other values of the column decide.
    private mutating func changeCells(
        of rows: [RowID], columns: Range<Int>, to new: (_ row: Int, _ column: Int) -> (text: String?, type: ValueType?),
    ) throws(CellsProblem) {
        let file = current
        var changes: [EditedFile.Change] = [], targets: Set<RowID>?, types: [Int: ValueType?] = [:]
        // Looking through a column takes time, so it is done once and only if it matters.
        func commonType(_ column: Int) -> ValueType? {
            if let known = types[column] { return known }
            let mine = targets ?? Set(rows)
            targets = mine
            let type = file.commonType(ofColumn: column, table: 0) { mine.contains($0) && file.canChangeType($0, column: column) }
            types[column] = .some(type)
            return type
        }
        for (index, row) in rows.enumerated() {
            for column in columns {
                let (text, type) = new(index, column)
                do {
                    if let change = try file.changePasting(text, into: row, column: column, like: { type ?? commonType(column) }) { changes.append(change) }
                } catch {
                    throw CellsProblem(row: row, column: column, problem: error)
                }
            }
        }
        if !changes.isEmpty { perform(changes) }
    }
}

extension EditedFile {
    /// Whether a cell was null or missing in the file, so that it takes the type of what is typed.
    func canChangeType(_ row: RowID, column: Int) -> Bool {
        if row.isAdded { return true }
        let first = original.type(of: original.cell(row, column: column))
        return first == .null || first == .missing
    }

    /// The change that puts a pasted text into a cell, or nil if nothing changes.
    func changePasting(_ new: String?, into row: RowID, column: Int, like wanted: () -> ValueType?) throws(EditProblem) -> Change? {
        if original.kind == .csv { return try change(row, column: column, to: new ?? "") }
        let isBlank = new?.isEmpty ?? true
        switch type(row, column: column) {
        case .container: throw .isContainer
        case .null, .missing: if isBlank { return nil }
        case .number, .truth: if isBlank || new == "null" { return try changeEmptying(row, column: column) }
        case .text, .field: break
        }
        guard let new else { return try changeEmptying(row, column: column) }
        return try change(row, column: column, to: new, like: wanted)
    }

    /// The change that takes away the text, number or truth of a JSON cell.
    private func changeEmptying(_ row: RowID, column: Int) throws(EditProblem) -> Change? {
        if !row.isAdded {
            let id = original.cell(row, column: column)
            if original.type(of: id) == .missing { return .value(id, old: edits[id], new: nil) }
        }
        return try change(row, column: column, to: "null", as: .null)
    }
}
