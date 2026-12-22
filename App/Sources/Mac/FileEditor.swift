#if os(macOS)
    import DevDataCore
    import DevDataFiles
    import Foundation
    import Observation

    /// Questions the user has to answer. Tests answer them without a window.
    @MainActor
    protocol EditorPrompts {
        func saveBeforeClosing(_ name: String) async -> ClosingAnswer
        /// - Parameter isMissing: the file is gone, so there is no other version to keep.
        func versionToKeep(_ message: String, isMissing: Bool) async -> ConflictAnswer
    }

    enum ClosingAnswer: Sendable { case save, discard, cancel }
    enum ConflictAnswer: Sendable { case mine, other, cancel }

    /// The app's own surroundings, so that tests can use a temporary folder and a fixed time.
    struct EditorSurroundings: Sendable {
        var storage: AppFolders
        var now: @Sendable () -> Date
        /// Called with each file the user opened.
        var noteOpened: @MainActor @Sendable (URL) -> Void = { _ in }

        static let app = EditorSurroundings(
            storage: AppFolders(.applicationSupportDirectory.appending(path: "DevData")), now: { Date() }, noteOpened: { RecentFiles.shared.add($0) },
        )
    }

    /// One open file on the Mac: its changes, the filter, saving, and keeping unsaved changes for after a crash.
    @MainActor @Observable
    final class FileEditor {
        private(set) var session: EditSession
        /// Goes up when the grid has to be read again.
        private(set) var revision = 0
        /// A row to show and select after a change.
        private(set) var jump: GridJump?
        private(set) var isSaving = false
        /// Something the user has to know.
        var message: String?
        /// The version that lost in a conflict, while the message about it is shown.
        private(set) var copy: URL?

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
        @ObservationIgnored private(set) lazy var sql = SQLModel(self, storage: surroundings.storage)

        /// Takes over a value that is still being typed. Returns false if it was refused and is still open.
        @ObservationIgnored var finishTyping: () -> Bool = { true }
        /// Moves the keyboard to the table, so that Undo means the table and not a text that was typed before.
        @ObservationIgnored var focusTable: () -> Void = {}
        /// The selected rows of the table, or those around the selected values of the tree.
        @ObservationIgnored var selectedRows: () -> [RowID] = { [] }
        /// Called with each SQL statement that was carried out, and what came of it.
        @ObservationIgnored var recordSQL: (_ statement: String, _ outcome: String) -> Void = { _, _ in }
        /// Opens the file again as it is on the disk, and then says where the copy of the lost version is, if there is one.
        @ObservationIgnored var reopen: (_ copy: URL?) -> Void = { _ in }

        @ObservationIgnored let access: FileAccess
        @ObservationIgnored private let surroundings: EditorSurroundings
        @ObservationIgnored private let prompts: any EditorPrompts
        @ObservationIgnored private let keeper: ChangeKeeper
        @ObservationIgnored private var keeping: Task<Void, Never>?
        @ObservationIgnored private var hasNewsToKeep = false
        @ObservationIgnored private var hasToldAboutKeeping = false
        @ObservationIgnored private var filtering: Task<Void, Never>?
        /// What the disk held when the file was opened or saved last.
        @ObservationIgnored private(set) var onDisk: [UInt8]

        init(_ session: EditSession, onDisk: [UInt8], access: FileAccess, isRecovered: Bool, surroundings: EditorSurroundings, prompts: any EditorPrompts) {
            self.session = session
            showsTree = !session.current.original.hasTable
            self.onDisk = onDisk
            self.access = access
            self.surroundings = surroundings
            self.prompts = prompts
            keeper = ChangeKeeper(surroundings.storage.recovery(of: access.url), base: session.current.original.bytes, hasBase: isRecovered)
        }

        var name: String { access.url.lastPathComponent }
        var backups: BackupFolder { surroundings.storage.backups(of: access.url) }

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

        func change<Result>(_ body: (inout EditSession) throws -> Result) -> Result? {
            guard !isSaving else { return nil }
            do {
                let result = try body(&session)
                revision += 1
                keepChanges()
                return result
            } catch {
                message = (error as? EditProblem)?.message ?? error.localizedDescription
                return nil
            }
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

        // MARK: Saving

        /// Returns whether everything is saved.
        @discardableResult
        func save() async -> Bool {
            guard finishTyping(), !isSaving else { return false }
            guard session.isDirty else { return true }
            let snapshot = session.snapshot
            return await write { saver, expected in try saver.save(snapshot.file, over: expected) } whenSaved: { $0.session.markSaved(snapshot) }
        }

        /// Puts an earlier version back in place of the file. Only without unsaved changes.
        func restore(_ version: BackupFolder.Version) async -> Bool {
            guard finishTyping(), !isSaving, !session.isDirty else { return false }
            let backups = backups
            return await write { saver, expected in try saver.restore(backups.contents(of: version), over: expected) } whenSaved: { $0.reopen(nil) }
        }

        /// Nothing can be changed while this runs, so no change can be lost between a question and its answer.
        private func write(_ body: @escaping @Sendable (FileSaver, [UInt8]) throws -> SavedFile, whenSaved: (FileEditor) -> Void) async -> Bool {
            isSaving = true
            defer { isSaving = false }
            let expected = onDisk, saver = saver
            do {
                return try await finish(Self.inBackground { try body(saver, expected) }, whenSaved)
            } catch let SaveProblem.conflict(state) where session.isDirty {
                return await resolve(state, saver: saver, expected: expected)
            } catch {
                message = Self.text(error)
                return false
            }
        }

        /// The file is no longer what was opened. Whichever version loses is kept as a copy.
        private func resolve(_ state: DiskState, saver: FileSaver, expected: [UInt8]) async -> Bool {
            let snapshot = session.snapshot
            do {
                switch await prompts.versionToKeep(SaveProblem.conflict(state).message, isMissing: state == .missing) {
                case .cancel: return false
                case .mine:
                    let saved = try await Self.inBackground { try saver.saveKeepingDiskVersionAsCopy(snapshot.file, over: expected) }
                    return finish(saved) { $0.session.markSaved(snapshot) }
                case .other:
                    let copy = try await Self.inBackground { try saver.keepEditsAsCopy(snapshot.file) }
                    await release()
                    reopen(URL(filePath: copy))
                    return false
                }
            } catch {
                message = Self.text(error)
                return false
            }
        }

        private static func text(_ error: any Error) -> String {
            (error as? SaveProblem)?.message ?? (error as? OpenProblem)?.message ?? error.localizedDescription
        }

        private func finish(_ saved: SavedFile, _ whenSaved: (FileEditor) -> Void) -> Bool {
            onDisk = saved.bytes
            whenSaved(self)
            keepChanges()
            if let copy = saved.copy { tellAboutCopy(URL(filePath: copy), warning: saved.warning) } else if let warning = saved.warning { message = warning }
            return true
        }

        func tellAboutCopy(_ url: URL, warning: String? = nil) {
            copy = url
            message = ["The other version was kept as a copy: \(url.path)", warning].compactMap(\.self).joined(separator: "\n\n")
        }

        func closeMessage() {
            message = nil
            copy = nil
        }

        private var saver: FileSaver {
            let storage = surroundings.storage, url = access.url
            return FileSaver(
                file: DiskFile(url), backups: storage.backups(of: url), copies: storage.conflictCopies(of: url),
                memory: SystemMemory.memoryGuard, now: surroundings.now,
            )
        }

        private nonisolated static func inBackground<Result: Sendable>(_ body: @escaping @Sendable () throws -> Result) async throws -> Result {
            try await Task.detached(priority: .userInitiated) { try body() }.value
        }

        // MARK: Closing

        /// Asks about unsaved changes. True if the file can be closed; `release` then has to follow.
        func mayClose() async -> Bool {
            guard finishTyping(), !isSaving else { return false }
            guard session.isDirty else { return true }
            switch await prompts.saveBeforeClosing(name) {
            case .save: return await save()
            case .discard: return true
            case .cancel: return false
            }
        }

        /// Whether closing needs no question and nothing is still being written.
        var isSettled: Bool { !session.isDirty && !isSaving && keeping == nil }

        /// The file is closed: its unsaved changes are no longer kept.
        func release() async {
            filtering?.cancel()
            sql.cancel()
            await keeping?.value
            do { try await keeper.update(nil) } catch { message = error.localizedDescription }
        }

        // MARK: Surviving a crash

        /// Writes the unsaved changes to the app's own storage after each change. While that is busy, only the newest state waits.
        private func keepChanges() {
            hasNewsToKeep = true
            guard keeping == nil else { return }
            keeping = Task {
                while hasNewsToKeep {
                    hasNewsToKeep = false
                    do {
                        try await keeper.update(session.isDirty ? session : nil)
                    } catch where !hasToldAboutKeeping {
                        hasToldAboutKeeping = true
                        message = "Unsaved changes would be lost in a crash, because they cannot be kept. \(error.localizedDescription)"
                    } catch {}
                }
                keeping = nil
            }
        }

        func keepingSettled() async { await keeping?.value }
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
                if shown != nil { shown = nil; revision += 1 }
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
                    revision += 1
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
