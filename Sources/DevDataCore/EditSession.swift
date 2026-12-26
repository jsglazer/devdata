/// The changes to one opened file with undo and redo, and what of them is saved. Undo works across a save.
public struct EditSession: Sendable {
    private struct Step: Sendable {
        /// Where the table stands after this step. Never used twice.
        let state: Int
        let changes: [EditedFile.Change]
    }

    /// Marks one moment of the session, for a save that finishes later.
    public struct Snapshot: Sendable {
        public let file: EditedFile
        let state: Int
    }

    public private(set) var current: EditedFile
    /// What was saved last, or the file as it was opened.
    public private(set) var saved: EditedFile
    private var savedState = 0
    private var undoSteps: [Step] = []
    private var redoSteps: [Step] = []
    private var firstState = 0
    /// What the last undo or redo changed first, to show it in the tree.
    public private(set) var lastChanged: TreeNode?
    private var lastState = 0

    public init(_ file: DataFile) {
        current = EditedFile(file)
        saved = current
    }

    public var canUndo: Bool { !undoSteps.isEmpty }
    public var canRedo: Bool { !redoSteps.isEmpty }
    private var state: Int { undoSteps.last?.state ?? firstState }
    public var isDirty: Bool { state != savedState }
    public var snapshot: Snapshot { Snapshot(file: current, state: state) }

    public mutating func markSaved(_ snapshot: Snapshot) {
        saved = snapshot.file
        savedState = snapshot.state
    }

    /// Changes one cell. Returns false if it already has this text.
    @discardableResult
    public mutating func set(_ row: RowID, column: Int, to text: String) throws(EditProblem) -> Bool {
        try perform(current.change(row, column: column, to: text))
    }

    /// Changes one value of the tree. Returns false if it already has this text.
    @discardableResult
    public mutating func set(_ node: TreeNode, to text: String) throws(EditProblem) -> Bool {
        try perform(current.change(node, to: text))
    }

    private mutating func perform(_ change: EditedFile.Change?) -> Bool {
        guard let change else { return false }
        perform([change])
        return true
    }

    public mutating func deleteRows(_ rows: [RowID]) {
        let rows = rows.filter(current.isPresent)
        if !rows.isEmpty { perform([.rows(rows, areDeleted: true)]) }
    }

    /// Adds an empty row after another one, or first in the table.
    public mutating func addRow(after row: RowID?) throws(EditProblem) -> RowID {
        let new = try current.prepareRow(after: row)
        perform([new.change])
        return new.row
    }

    /// Inserts an empty column.
    /// - Parameter place: where it will be in the table.
    @discardableResult
    public mutating func insertColumn(named name: String, at place: Int) throws(EditProblem) -> ColumnID {
        let new = try current.prepareColumn(named: name, at: place)
        perform([new.change])
        return new.column
    }

    public mutating func deleteColumn(at place: Int) throws(EditProblem) { try perform([current.changeDeletingColumn(at: place)]) }

    /// Returns false if it is there already.
    @discardableResult
    public mutating func moveColumn(from old: Int, to place: Int) throws(EditProblem) -> Bool {
        try perform(current.changeMovingColumn(from: old, to: place))
    }

    /// Makes the changes of a preview, exactly as they were shown, as one step. Nothing is computed again.
    /// Returns false if something else was changed since the preview.
    public mutating func apply(_ proposal: ProposedChanges) -> Bool {
        guard proposal.state == state else { return false }
        if !proposal.changes.isEmpty { perform(proposal.changes) }
        return true
    }

    private mutating func perform(_ changes: [EditedFile.Change]) {
        for change in changes { current.apply(change) }
        lastState += 1
        undoSteps.append(Step(state: lastState, changes: changes))
        redoSteps = []
    }

    /// Takes back the last step. Returns a row that it changed, to show it.
    @discardableResult
    public mutating func undo() -> RowID? {
        guard let step = undoSteps.popLast() else { return nil }
        for change in step.changes.reversed() { current.apply(change.opposite) }
        redoSteps.append(step)
        lastChanged = step.changes.first.flatMap(node)
        return step.changes.first.flatMap(row)
    }

    @discardableResult
    public mutating func redo() -> RowID? {
        guard let step = redoSteps.popLast() else { return nil }
        for change in step.changes { current.apply(change) }
        undoSteps.append(step)
        lastChanged = step.changes.first.flatMap(node)
        return step.changes.first.flatMap(row)
    }

    private func node(of change: EditedFile.Change) -> TreeNode? {
        switch change {
        case let .value(id, _, _): .value(id)
        case let .addedCell(row, column, _, _): .addedCell(row, column: column)
        case let .rows(rows, _): rows.first.flatMap(current.original.node(of:))
        // Only a CSV file has these, and it has no tree.
        case .addedColumnCell, .columns: nil
        }
    }

    private func row(of change: EditedFile.Change) -> RowID? {
        switch change {
        case let .value(id, _, _): current.original.row(of: id)
        case let .addedCell(row, _, _, _): row
        case let .rows(rows, _): rows.first
        case let .addedColumnCell(row, _, _, _): row
        case .columns: nil
        }
    }

    // MARK: Surviving a crash

    /// What has to be kept, beside the opened file's bytes, to continue after a crash.
    public struct Record: Codable, Sendable {
        let kind: String
        let encoding: String
        let separator: String?
        let saved: EditedFile.Record
        let current: EditedFile.Record
    }

    public var record: Record {
        let options = current.original.options
        return Record(
            kind: options.kind.rawValue, encoding: current.original.encoding.rawValue, separator: options.separator?.rawValue,
            saved: saved.record, current: current.record,
        )
    }

    /// Continues with recorded changes. They are unsaved, and there is nothing to undo.
    public init(bytes: [UInt8], record: Record, memory: MemoryGuard) throws {
        guard let kind = DataFile.Kind(rawValue: record.kind), let encoding = TextEncoding(rawValue: record.encoding)
        else { throw RecordProblem.doesNotFit }
        let options = DataFile.Options(kind: kind, encoding: encoding, separator: record.separator.flatMap(Separator.init(rawValue:)))
        let file = try DataFile(bytes: bytes, options: options, memory: memory)
        saved = try EditedFile(file, repeating: record.saved)
        current = try EditedFile(file, repeating: record.current)
        firstState = 1
        lastState = 1
    }

    /// What the disk held after the last save, or when the file was opened.
    public func savedBytes(memory: MemoryGuard) throws -> [UInt8] { try saved.composed(memory: memory).bytes }
}
