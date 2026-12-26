/// The rules for a new text in a cell or a value of the tree.
extension EditedFile {
    /// Changes one value. Going back to the original text removes the edit.
    public mutating func set(_ id: ValueID, to new: String) throws(EditProblem) {
        if let change = try change(.value(id), to: new) { apply(change) }
    }

    /// The change that sets a cell, or nil if it already has this text.
    func change(_ row: RowID, column: Int, to new: String) throws(EditProblem) -> Change? {
        try change(row, column: column, to: new) { commonType(ofColumn: column, table: row.table) { $0 == row } }
    }

    /// - Parameter wanted: the type that a null or missing value gets, if the text can have it.
    func change(_ row: RowID, column: Int, to new: String, like wanted: () -> ValueType?) throws(EditProblem) -> Change? {
        guard !new.isSameText(as: text(row, column: column) ?? "") else { return nil }
        if original.kind == .csv { return try changeField(row, columnID(at: column), to: new) }
        let first: ValueType = row.isAdded ? .null : original.type(of: original.cell(row, column: column))
        guard first == .null || first == .missing else {
            let type = type(row, column: column), wanted = type == .null ? first : type
            try check(new, as: wanted)
            return try change(row, column: column, to: new, as: wanted)
        }
        if type(row, column: column) == .missing, !original.canFill(column: column, of: row.table) { throw .isMissing }
        // A value that was null or missing in the file can become so again.
        if first == .null, new == "null" { return try change(row, column: column, to: new, as: .null) }
        if first == .missing,
           new.isEmpty { return edits[original.cell(row, column: column)].map { .value(original.cell(row, column: column), old: $0, new: nil) } }
        let isPlainText = ValueType.filling(new, like: nil) == .text
        return try change(
            row,
            column: column,
            to: new,
            as: isPlainText ? .text : .filling(new, like: wanted()),
        )
    }

    private func changeField(_ row: RowID, _ column: ColumnID, to new: String) throws(EditProblem) -> Change? {
        guard let index = column.added else { return try change(row, column: column.number, to: new, as: .field) }
        _ = try original.encoded(new)
        return .addedColumnCell(row, column: column, old: addedColumns[index].cells[row], new: new.isEmpty ? nil : new)
    }

    /// The change that sets a value of the tree, or nil if it already has this text.
    func change(_ node: TreeNode, to new: String) throws(EditProblem) -> Change? {
        switch node {
        case let .addedCell(row, column): return try change(row, column: column, to: new)
        case .addedRow: throw .isContainer
        case let .value(id):
            let first = original.type(of: id)
            // The column of a table says what a null in it becomes. For all others the text itself does.
            if first == .null || first == .missing, let cell = original.cell(of: id) { return try change(cell.row, column: cell.column, to: new) }
            guard !new.isSameText(as: string(id)) else { return nil }
            guard first != .null else { return try change(id, to: new, as: new == "null" ? .null : .filling(new, like: nil)) }
            try check(new, as: first)
            // A value that was emptied becomes again what it was.
            return try change(id, to: new, as: type(of: id) == .null ? first : type(of: id))
        }
    }

    /// A number stays a number and text stays text.
    private func check(_ new: String, as type: ValueType) throws(EditProblem) {
        if type == .container { throw .isContainer }
        if type == .number, !JSONIndex.isNumber(new) { throw .notANumber(new) }
        if type == .truth, new != "true", new != "false" { throw .notTrueOrFalse(new) }
    }

    /// The change that gives a cell this text and type, or nil if it has them already.
    /// - Parameter column: the number of a column of the opened file.
    func change(_ row: RowID, column: Int, to new: String, as type: ValueType) throws(EditProblem) -> Change? {
        guard let index = row.added else { return try change(original.cell(row, column: column), to: new, as: type) }
        let old = added[index][column], edit = Edit(new: new, type: type)
        guard !edit.isSame(as: old) else { return nil }
        _ = try original.encoded(new)
        return .addedCell(row, column: column, old: old, new: edit)
    }

    func change(_ id: ValueID, to new: String, as newType: ValueType) throws(EditProblem) -> Change? {
        guard type(of: id) != newType || !new.isSameText(as: string(id)) else { return nil }
        if original.type(of: id) == newType, new.isSameText(as: original.string(id)) { return .value(id, old: edits[id], new: nil) }
        _ = try original.encoded(new)
        return .value(id, old: edits[id], new: Edit(new: new, type: newType))
    }

    func type(_ row: RowID, column: Int) -> ValueType {
        if original.kind == .csv { return .field }
        return row.added.map { added[$0][column].type } ?? type(of: original.cell(row, column: column))
    }

    /// Why a cell cannot be changed at all, to say so before anything is typed.
    public func problemEditing(_ row: RowID, column: Int) -> EditProblem? {
        switch type(row, column: column) {
        case .container: .isContainer
        case .missing: original.canFill(column: column, of: row.table) ? nil : .isMissing
        case .field, .text, .number, .truth, .null: nil
        }
    }

    /// The type that all values of a column have, apart from null and missing ones. Nil if they differ or there are none.
    /// - Parameter isLeftOut: tells which rows do not count.
    func commonType(ofColumn column: Int, table: Int, without isLeftOut: (RowID) -> Bool = { _ in false }) -> ValueType? {
        var found: ValueType?
        for row in rows(of: table) {
            let type = type(row, column: column)
            if type == .null || type == .missing || type == found || isLeftOut(row) { continue }
            guard found == nil, type != .container else { return nil }
            found = type
        }
        return found
    }

    /// An empty CSV row, or a JSON row with the names of the row before it, each null until it is filled in.
    func newRow(like previous: RowID?, after anchor: Int) -> AddedRow {
        guard original.kind != .csv else { return AddedRow(after: anchor, cells: Array(repeating: "", count: original.columnCount)) }
        let model = previous ?? RowID(original: 0)
        let types = (0 ..< columnCount).map { column -> ValueType in
            original.canFill(column: column, of: 0) && type(model, column: column) != .missing ? .null : .missing
        }
        return AddedRow(after: anchor, cells: types.map { $0 == .null ? "null" : "" }, types: types)
    }

    /// Whether a recorded row can be written into this file.
    func isCorrect(_ row: AddedRow) -> Bool {
        guard original.kind != .csv else { return row.types == nil }
        guard let types = row.types, types.count == row.cells.count, canAddRows else { return false }
        return types.indices.allSatisfy { column in
            types[column] == .missing ? row.cells[column].isEmpty
                : original.canFill(column: column, of: 0) && Self.canWrite(row.cells[column], as: types[column], over: .null)
        }
    }

    /// Whether a text is a correct value of a type, and a value of the old type can become one.
    static func canWrite(_ text: String, as type: ValueType, over old: ValueType) -> Bool {
        guard old != .field, old != .container else { return false }
        return switch type {
        case .text: true
        case .number: JSONIndex.isNumber(text)
        case .truth: text == "true" || text == "false"
        case .null: text == "null"
        case .field, .missing, .container: false
        }
    }
}

extension EditedFile.Edit {
    func isSame(as other: Self) -> Bool { type == other.type && new.isSameText(as: other.new) }

    /// As it is written in a JSON file.
    var jsonText: String { type == .text ? JSONIndex.literal(new) : new }
}

extension ValueType {
    /// What a text becomes in place of a null or missing value.
    /// - Parameter wanted: the type of the other values in its column, or nil if there is none in common.
    static func filling(_ text: String, like wanted: ValueType?) -> ValueType {
        let isTruth = text == "true" || text == "false"
        return switch wanted {
        case .text: .text
        case .truth where isTruth: .truth
        default: JSONIndex.isNumber(text) ? .number : isTruth && wanted == nil ? .truth : .text
        }
    }
}

extension DataFile {
    /// Whether a row without this name can get it. The second of two equal names cannot be added.
    func canFill(column: Int, of table: Int) -> Bool {
        if case let .json(_, tables) = content { tables[table].columns[column].occurrence == 0 } else { false }
    }

    /// The cell of a table that is exactly this value.
    func cell(of id: ValueID) -> (row: RowID, column: Int)? {
        if let place = missingPlace(id) { return place }
        guard let row = row(of: id) else { return nil }
        return (0 ..< columnCount(of: row.table)).first { value(row, column: $0) == id }.map { (row, $0) }
    }
}
