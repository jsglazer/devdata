import DevDataCore
import DevDataDrawings
import DevDataFiles
import DevDataSQL
import Foundation
import Observation
#if os(macOS)
    import DevDataSQLChanges
#endif

/// The SQL pane of one open file. Statements run in the background. On the Mac, changes are only made after their preview.
/// The iPhone and iPad app has `SELECT` only: it does not contain the module that can change something.
@MainActor @Observable
final class SQLModel {
    #if os(macOS)
        struct Preview: Identifiable {
            let id = UUID()
            let statement: String
            let proposal: ProposedChanges
            let typeChanges: Int
            let notes: [String]
        }

        var preview: Preview?
    #endif

    var isShown = false
    var text: String
    private(set) var isRunning = false
    private(set) var problem: String?
    /// How the last statement went.
    private(set) var status = ""
    private(set) var result: QueryResult?
    /// Goes up with each result, so that the view knows when to read it.
    private(set) var resultNumber = 0
    private(set) var naIsText = false
    /// The names in the file as it is now, or as it was last if it is closed.
    var names: SQLNames { editor.map { SQLNames($0.session.current) } ?? firstNames }
    @ObservationIgnored private let firstNames: SQLNames
    let queries: SavedQueriesModel
    /// The saved query that the statement was taken from.
    private(set) var usedName: String?

    @ObservationIgnored var copyText: @MainActor (String) -> Void = { Clipboard.copy($0) }
    @ObservationIgnored private weak var editor: FileEditor?
    @ObservationIgnored private let storage: AppFolders
    @ObservationIgnored private var running: Task<Void, Never>?

    init(_ editor: FileEditor) {
        self.editor = editor
        storage = editor.surroundings.storage
        queries = SavedQueriesModel(editor.access.url, columns: editor.session.current.columns, surroundings: editor.surroundings)
        firstNames = SQLNames(editor.session.current)
        text = "SELECT * FROM \(Self.quoted(firstNames.tables.first?.name ?? "data"))"
        do { naIsText = try storage.settings(of: editor.access.url).naIsText } catch { problem = error.userMessage }
    }

    /// A name as it has to be typed.
    static func quoted(_ name: String) -> String {
        name.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil ? name : "\"\(name.replacing("\"", with: "\"\""))\""
    }

    /// Continues where the pane was before the file was read again.
    func takeOver(_ old: SQLModel) {
        (isShown, text, status, problem) = (old.isShown, old.text, old.status, old.problem)
        usedName = old.usedName
        (result, resultNumber) = (old.result, old.resultNumber)
    }

    /// Remembered by DevData. The file is not changed.
    func setNAIsText(_ new: Bool) {
        guard let editor else { return }
        naIsText = new
        do {
            var settings = try storage.settings(of: editor.access.url)
            settings.naIsText = new
            try storage.keep(settings, of: editor.access.url)
        } catch { problem = "This choice could not be kept. \(error.userMessage)" }
    }

    /// Runs a saved query. An UPDATE or DELETE shows its preview like one that was typed.
    func use(_ query: SavedQuery) {
        guard !isRunning else { return }
        text = query.sql
        usedName = query.name
        run()
    }

    func save(as name: String) async {
        await queries.save(text, as: name)
        if queries.problem == nil { usedName = name }
    }

    func run() {
        guard let editor, !isRunning, editor.finishTyping() else { return }
        let snapshot = editor.session.snapshot, sql = text, naIsText = naIsText, start = ContinuousClock.now
        #if os(macOS)
            work {
                let outcome = try SQLStatement.run(sql, on: snapshot, naIsText: naIsText, memory: SystemMemory.memoryGuard)
                // Counted here, because there can be millions.
                if case let .changes(proposal, _) = outcome { return (outcome, proposal.list.typeChangeCount) }
                return (outcome, 0)
            } then: { [weak self] outcome, typeChanges in
                self?.show(outcome, of: sql, typeChanges, time: ContinuousClock.now - start)
            }
        #else
            work { try SQL.select(sql, in: snapshot.file, naIsText: naIsText, memory: SystemMemory.memoryGuard) } then: { [weak self] rows in
                self?.show(rows, of: sql, time: ContinuousClock.now - start)
            }
        #endif
    }

    /// Copies the statement in DevDraw's language, but only if that gives the same result for this file.
    func copyAsDevDrawQuery() {
        guard let editor, !isRunning, editor.finishTyping() else { return }
        let file = editor.session.current, sql = text, naIsText = naIsText
        work { try DevDrawCopy(sql, in: file, naIsText: naIsText, memory: SystemMemory.memoryGuard) } then: { [weak self] copy in
            guard let self else { return }
            copyText(copy.text)
            let table = copy.table.isEmpty ? "" : " In DevDraw, choose the table “\(copy.table)”."
            status = "Copied: \(copy.text)\(table) Checked on this file: both give the same \(Self.count(copy.count, "cell"))."
        }
    }

    private func work<Result: Sendable>(_ body: @escaping @Sendable () throws -> Result, then finish: @escaping @MainActor (Result) -> Void) {
        problem = nil
        status = ""
        isRunning = true
        running = Task {
            do {
                let result = try await inBackground(body)
                isRunning = false
                finish(result)
            } catch {
                isRunning = false
                if error is CancellationError { status = "Cancelled" } else { problem = error.userMessage }
            }
        }
    }

    private func show(_ rows: QueryResult, of statement: String, time: Duration) {
        result = rows
        resultNumber += 1
        let seconds = time.formatted(.units(allowed: [.seconds], width: .narrow, fractionalPart: .show(length: 2)))
        editor?.recordSQL(statement, Self.count(rows.rowCount, "row"))
        status = (["\(Self.count(rows.rowCount, "row")) in \(seconds)"] + rows.notes).joined(separator: " · ")
    }

    #if os(macOS)
        private func show(_ outcome: SQLStatement.Outcome, of statement: String, _ typeChanges: Int, time: Duration) {
            switch outcome {
            case let .rows(rows): show(rows, of: statement, time: time)
            case let .changes(proposal, notes):
                if proposal.isEmpty {
                    let found = proposal.matchedRows == 0 ? "No rows found." : "\(Self.count(proposal.matchedRows, "row")) found, and none needs a change."
                    editor?.recordSQL(statement, "no changes")
                    status = ([found] + notes).joined(separator: " · ")
                } else { preview = Preview(statement: statement, proposal: proposal, typeChanges: typeChanges, notes: notes) }
            }
        }

    #endif

    static func count(_ number: Int, _ word: String) -> String { "\(number.formatted()) \(word)\(number == 1 ? "" : "s")" }

    func cancel() { running?.cancel() }
    func settled() async { await running?.value }

    #if os(macOS)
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
    #endif
}
