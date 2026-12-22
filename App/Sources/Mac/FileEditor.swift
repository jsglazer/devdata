#if os(macOS)
    import DevDataCore
    import DevDataFiles
    import Foundation
    import Observation

    /// One open data file on the Mac: its rows on screen, its changes and the filter.
    @MainActor @Observable
    final class FileEditor: DocumentEditor<EditSession>, OpenDocument {
        /// A row to show and select after a change.
        private(set) var jump: GridJump?

        private(set) var filter = FilterChoice()
        private(set) var filterProblem: String?
        private(set) var isFiltering = false
        /// The rows that match the filter and where they are in the table, or nil without a filter.
        private(set) var shown: JSONTree.Shown?

        /// Whether the tree is on screen instead of the table.
        private(set) var showsTree: Bool
        /// A value to show and select in the tree.
        private(set) var treeJump: TreeJump?

        /// The SQL pane below the table.
        @ObservationIgnored private(set) lazy var sql = SQLModel(self)

        /// Moves the keyboard to the table, so that Undo means the table and not a text that was typed before.
        @ObservationIgnored var focusTable: () -> Void = {}
        /// The selected rows of the table, or those around the selected values of the tree.
        @ObservationIgnored var selectedRows: () -> [RowID] = { [] }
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

        private func index(of row: RowID) -> Int? {
            if let shown { return shown.rows.firstIndex(of: row) }
            return (0 ..< session.current.rowCount).first { session.current.row(at: $0) == row }
        }

        // MARK: Changes

        /// Changes one cell. Returns false if the text was refused; the user is told why.
        /// Takes the row itself and not its index, because the shown rows can change while a value is typed.
        func set(_ row: RowID, column: Int, to text: String) -> Bool {
            change { try $0.set(row, column: column, to: text) } != nil
        }

        func deleteRows(_ indexes: IndexSet) {
            guard deleteRows(indexes.map(row)) else { return }
            if let first = indexes.first, shownCount > 0 { jump = GridJump(row: min(first, shownCount - 1), selects: true) }
        }

        func deleteRows(_ rows: [RowID]) -> Bool {
            guard finishTyping(), change({ $0.deleteRows(rows) }) != nil else { return false }
            updateShown { $0.filter(session.current.isPresent) }
            return true
        }

        /// Adds an empty row below another one, or at the end.
        func addRow(below index: Int?) { addRow(after: index.map(row)) }

        func addRow(after given: RowID?) {
            guard finishTyping() else { return }
            let previous = given ?? (shownCount > 0 ? row(shownCount - 1) : nil)
            guard let new = change({ try $0.addRow(after: previous) }) else { return }
            // It is shown even though it does not match the filter. Otherwise it could not be filled in.
            updateShown { rows in
                var rows = rows
                rows.insert(new, at: previous.flatMap(rows.firstIndex).map { $0 + 1 } ?? 0)
                return rows
            }
            jump = index(of: new).map { GridJump(row: $0, selects: true) }
            if showsTree { treeJump = session.current.node(of: new).map { TreeJump(node: $0) } }
        }

        /// Makes the changes of an SQL preview. Returns false if they no longer fit the table.
        func apply(_ proposal: ProposedChanges) -> Bool {
            guard finishTyping(), change({ $0.apply(proposal) }) == true else { return false }
            focusTable()
            if isFiltered { updateShown { $0.filter(session.current.isPresent) }; applyFilter() }
            return true
        }

        func undo() { step { $0.undo() } }
        func redo() { step { $0.redo() } }

        private func step(_ body: (inout EditSession) -> RowID?) {
            guard finishTyping(), let row = change(body) else { return }
            if showsTree, let node = session.lastChanged { treeJump = TreeJump(node: node) }
            guard let row else { return }
            if isFiltered { updateShown { $0.filter(session.current.isPresent) }; applyFilter() }
            if session.current.isPresent(row) { jump = index(of: row).map { GridJump(row: $0, selects: true) } }
        }

        /// Changes the list of shown rows and finds their numbers again. They are always in the order of the table.
        private func updateShown(_ body: ([RowID]) -> [RowID]) {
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
                        // A value that is being typed is taken over first, while its row is still where it was.
                        _ = finishTyping()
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

        /// Waits until the last search is done.
        func filterSettled() async { await filtering?.value }
    }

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
