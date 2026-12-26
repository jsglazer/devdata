import DevDataCore
import DevDataFiles
import Foundation
import Observation

/// One open data file: its rows on screen, its changes and the filter.
@MainActor @Observable
final class FileEditor: DocumentEditor<EditSession>, OpenDocument {
    /// Tells one opening of a file from the next. The object itself cannot, because a later one can get its place in memory.
    let id = UUID()
    /// A row to show and select after a change.
    var jump: GridJump?

    private(set) var filter = FilterChoice()
    private(set) var filterProblem: String?
    private(set) var isFiltering = false
    /// The rows that match the filter and where they are in the table, or nil without a filter.
    private(set) var shown: JSONTree.Shown? { didSet { shownVersion += 1 } }
    /// Goes up whenever other rows may be on screen because of the filter.
    @ObservationIgnored private(set) var shownVersion = 0

    /// Whether the tree is on screen instead of the table.
    private(set) var showsTree: Bool
    /// A value to show and select in the tree.
    var treeJump: TreeJump?

    /// The SQL pane below the table.
    @ObservationIgnored private(set) lazy var sql = SQLModel(self)

    /// Moves the keyboard to the table, so that Undo means the table and not a text that was typed before.
    @ObservationIgnored var focusTable: () -> Void = {}
    /// The selected rows of the table, or those around the selected values of the tree.
    @ObservationIgnored var selectedRows: () -> [RowID] = { [] }
    /// Fills the selected cells of the table down or to the right. Returns false if there is nothing to do.
    @ObservationIgnored var fillCells: (_ isDown: Bool) -> Bool = { _ in false }
    /// Called with each SQL statement that was carried out, and what came of it.
    @ObservationIgnored var recordSQL: (_ statement: String, _ outcome: String) -> Void = { _, _ in }
    @ObservationIgnored private var filtering: Task<Void, Never>?

    override init(
        _ session: EditSession, onDisk: [UInt8], access: FileAccess, isRecovered: Bool, surroundings: EditorSurroundings, prompts: any EditorPrompts,
    ) {
        showsTree = !session.current.original.hasTable
        super.init(session, onDisk: onDisk, access: access, isRecovered: isRecovered, surroundings: surroundings, prompts: prompts)
    }

    // MARK: The rows on screen

    var shownCount: Int { shown?.rows.count ?? session.current.rowCount }
    func row(_ index: Int) -> RowID { shown?.rows[index] ?? session.current.row(at: index) }
    /// The row's number in the whole table, from 1.
    func number(_ index: Int) -> Int { (shown?.positions[index] ?? index) + 1 }
    var isFiltered: Bool { shown != nil }

    func index(of row: RowID) -> Int? {
        if let shown { return shown.rows.firstIndex(of: row) }
        return (0 ..< session.current.rowCount).first { session.current.row(at: $0) == row }
    }

    // MARK: Changes

    /// Changes one cell. Returns false if the text was refused; the user is told why.
    /// Takes the row itself and not its index, because the shown rows can change while a value is typed.
    func set(_ row: RowID, column: Int, to text: String) -> Bool {
        change { try $0.set(row, column: column, to: text) } != nil
    }

    func undo() { step { $0.undo() } }
    func redo() { step { $0.redo() } }

    private func step(_ body: (inout EditSession) -> RowID?) {
        guard finishTyping() else { return }
        let columns = session.current.columnIDs
        guard let row = change(body) else { return }
        columnsChanged(from: columns)
        if showsTree, let node = session.lastChanged { treeJump = TreeJump(node: node) }
        guard let row else { return }
        if isFiltered { updateShown { $0.filter(session.current.isPresent) }; applyFilter() }
        if session.current.isPresent(row) { jump = index(of: row).map { GridJump(row: $0, selects: true) } }
    }

    /// Changes the list of shown rows and finds their numbers again. They are always in the order of the table.
    func updateShown(_ body: ([RowID]) -> [RowID]) {
        guard let rows = shown.map({ body($0.rows) }) else { return }
        var positions: [Int] = []
        positions.reserveCapacity(rows.count)
        for position in 0 ..< session.current.rowCount where positions.count < rows.count && session.current.row(at: position) == rows[positions.count] {
            positions.append(position)
        }
        shown = .init(rows: rows, positions: positions)
    }

    /// - Parameter node: a value to show there, for the tree.
    func show(tree: Bool, at node: TreeNode? = nil) {
        guard finishTyping(), tree ? session.current.original.hasTree : session.current.original.hasTable else { return }
        showsTree = tree
        treeJump = node.map { TreeJump(node: $0) }
    }

    override func release() async {
        filtering?.cancel()
        sql.cancel()
        await super.release()
    }

    /// Changed values may match the filter now, or no longer.
    func refreshed() { applyFilter() }
}

extension FileEditor {
    // MARK: Filter

    struct FilterChoice: Equatable {
        var pattern = ""
        var column: Int?
        var ignoresCase = true
    }

    /// - Parameter delay: waits for more typing before a search starts.
    func setFilter(_ choice: FilterChoice, delay: Duration = .zero) {
        guard choice != filter, finishTyping() else { return }
        filter = choice
        applyFilter(delay: delay)
    }

    /// Searches in the background. The table stays as it is until the result is there, and also if the expression cannot be used.
    func applyFilter(delay: Duration = .zero) {
        filtering?.cancel()
        filterProblem = nil
        isFiltering = false
        guard !filter.pattern.isEmpty else {
            if shown != nil { shown = nil; noteChange() }
            return
        }
        let choice = filter
        isFiltering = true
        filtering = Task {
            do {
                try await Task.sleep(for: delay)
                let search = try RowFilter(pattern: choice.pattern, column: choice.column, ignoresCase: choice.ignoresCase)
                // Rows may be added or deleted during the search. Then it starts again.
                while true {
                    let file = session.current, start = revision
                    let positions = try await search.positions(in: file)
                    try Task.checkCancellation()
                    guard start == revision else { continue }
                    #if os(macOS)
                        // A value that is being typed is taken over first, while its row is still where it was.
                        // On iPhone and iPad it is typed in a sheet, which stays as it is.
                        _ = finishTyping()
                    #endif
                    shown = .init(rows: positions.map(file.row(at:)), positions: positions)
                    break
                }
                noteChange()
                isFiltering = false
            } catch {
                guard !Task.isCancelled else { return }
                filterProblem = (error as? FilterProblem)?.message ?? error.localizedDescription
                isFiltering = false
            }
        }
    }

    /// The filter stays with its column when that one moves. Other cells may match now.
    func columnsChanged(from old: [ColumnID]) {
        let new = session.current.columnIDs
        guard new != old else { return }
        if let column = filter.column {
            filter.column = new.firstIndex(of: old[column])
            if filter.column == nil {
                let hadPattern = !filter.pattern.isEmpty
                filter = FilterChoice()
                if hadPattern { message = "The filter searched only the column that is gone, so it was removed." }
            }
        }
        applyFilter()
    }

    /// Waits until the last search is done.
    func filterSettled() async { await filtering?.value }
}

#if os(macOS)
    extension FileEditor {
        /// Whether a cell can be changed. If not, the user is told why.
        func canEdit(_ index: Int, column: Int) -> Bool {
            guard !isSaving else { return false }
            guard let problem = session.current.problemEditing(row(index), column: column) else { return true }
            message = problem.message
            return false
        }
    }
#endif

extension FileEditor {
    /// Changes one value of the tree. Returns false if the text was refused; the user is told why.
    func set(_ node: TreeNode, to text: String) -> Bool { change { try $0.set(node, to: text) } != nil }
}

/// A request to show and select a value of the tree.
struct TreeJump: Equatable {
    let id = UUID()
    let node: TreeNode
}
