#if os(macOS)
    import DevDataCore
    import DevDataFiles
    import DevDataSQL
    import DevDataSQLChanges
    import Foundation
    import Observation

    /// The SQL pane of one open file. Statements run in the background, and changes are only made after their preview.
    @MainActor @Observable
    final class SQLModel {
        struct Preview: Identifiable {
            let id = UUID()
            let statement: String
            let proposal: ProposedChanges
            let typeChanges: Int
            let notes: [String]
        }

        var isShown = false
        var text: String
        private(set) var isRunning = false
        private(set) var problem: String?
        /// How the last statement went.
        private(set) var status = ""
        private(set) var result: QueryResult?
        /// Goes up with each result, so that the view knows when to read it.
        private(set) var resultNumber = 0
        var preview: Preview?
        private(set) var naIsText = false
        let names: SQLNames

        @ObservationIgnored private weak var editor: FileEditor?
        @ObservationIgnored private let storage: AppFolders
        @ObservationIgnored private var running: Task<Void, Never>?

        init(_ editor: FileEditor, storage: AppFolders) {
            self.editor = editor
            self.storage = storage
            names = SQLNames(editor.session.current.original)
            text = "SELECT * FROM \(Self.quoted(names.tables.first?.name ?? "data"))"
            do { naIsText = try storage.settings(of: editor.access.url).naIsText } catch { problem = Self.text(error) }
        }

        /// A name as it has to be typed.
        static func quoted(_ name: String) -> String {
            name.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil ? name : "\"\(name.replacing("\"", with: "\"\""))\""
        }

        /// Continues where the pane was before the file was read again.
        func takeOver(_ old: SQLModel) {
            (isShown, text, status, problem) = (old.isShown, old.text, old.status, old.problem)
            (result, resultNumber) = (old.result, old.resultNumber)
        }

        /// Remembered by DevData. The file is not changed.
        func setNAIsText(_ new: Bool) {
            guard let editor else { return }
            naIsText = new
            do { try storage.keep(FileSettings(naIsText: new), of: editor.access.url) } catch { problem = "This choice could not be kept. \(Self.text(error))" }
        }

        func run() {
            guard let editor, !isRunning, editor.finishTyping() else { return }
            let snapshot = editor.session.snapshot, sql = text, naIsText = naIsText
            problem = nil
            status = ""
            isRunning = true
            running = Task {
                let start = ContinuousClock.now
                let work = Task.detached(priority: .userInitiated) {
                    let outcome = try SQLStatement.run(sql, on: snapshot, naIsText: naIsText, memory: SystemMemory.memoryGuard)
                    // Counted here, because there can be millions.
                    if case let .changes(proposal, _) = outcome { return (outcome, proposal.list.typeChangeCount) }
                    return (outcome, 0)
                }
                let done = await withTaskCancellationHandler { await work.result } onCancel: { work.cancel() }
                isRunning = false
                switch done {
                case let .success((outcome, typeChanges)): show(outcome, of: sql, typeChanges, time: ContinuousClock.now - start)
                case .failure(is CancellationError): status = "Cancelled"
                case let .failure(error): problem = Self.text(error)
                }
            }
        }

        private func show(_ outcome: SQLStatement.Outcome, of statement: String, _ typeChanges: Int, time: Duration) {
            switch outcome {
            case let .rows(rows):
                result = rows
                resultNumber += 1
                let seconds = time.formatted(.units(allowed: [.seconds], width: .narrow, fractionalPart: .show(length: 2)))
                editor?.recordSQL(statement, Self.count(rows.rowCount, "row"))
                status = (["\(Self.count(rows.rowCount, "row")) in \(seconds)"] + rows.notes).joined(separator: " · ")
            case let .changes(proposal, notes):
                if proposal.isEmpty {
                    let found = proposal.matchedRows == 0 ? "No rows found." : "\(Self.count(proposal.matchedRows, "row")) found, and none needs a change."
                    editor?.recordSQL(statement, "no changes")
                    status = ([found] + notes).joined(separator: " · ")
                } else { preview = Preview(statement: statement, proposal: proposal, typeChanges: typeChanges, notes: notes) }
            }
        }

        static func count(_ number: Int, _ word: String) -> String { "\(number.formatted()) \(word)\(number == 1 ? "" : "s")" }

        func cancel() { running?.cancel() }
        func settled() async { await running?.value }

        /// Makes exactly the changes that the preview shows, as one undo step.
        func apply() {
            guard let preview else { return }
            self.preview = nil
            guard editor?.apply(preview.proposal) == true else {
                problem = "The table was changed after this preview, so nothing was done. Run the statement again."
                return
            }
            editor?.recordSQL(preview.statement, Self.count(preview.proposal.list.count, "change"))
            status = "\(Self.count(preview.proposal.list.count, "change")) made. Undo takes them back, and Save writes them to the file."
        }

        private static func text(_ error: any Error) -> String {
            (error as? SQLProblem)?.message ?? (error as? EditProblem)?.message ?? (error as? OpenProblem)?.message ?? error.localizedDescription
        }
    }
#endif
