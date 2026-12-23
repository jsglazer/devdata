import DevDataCore
import DevDataDrawings
import DevDataFiles
import DevDataSamples
import Foundation
import Observation

/// Opens files in the background, and holds the one that is shown and its editor.
@MainActor @Observable
final class ViewerModel {
    struct Opened: Sendable {
        let name: String
        let file: DataFile
        let seconds: Double
        /// Memory of the whole app after opening, and the most it used.
        let memory: (now: Int, peak: Int)?
        let editing: Editing<EditSession>
    }

    struct OpenedDrawing: Sendable {
        let name: String
        let data: DrawingData
        let editing: Editing<DrawingSession>
    }

    /// What an editor starts with.
    struct Editing<Session: DocumentSession>: Sendable {
        let session: Session
        /// What the disk held last.
        let onDisk: [UInt8]
        let access: FileAccess
        let isRecovered: Bool
    }

    enum State: Sendable {
        case empty
        case loading(String)
        case shown(Opened)
        case drawing(OpenedDrawing)
        case choosingEncoding(URL, [TextEncoding])
        /// Changes from the last time were not saved.
        case unsavedChanges(URL)
        case failed(String)
    }

    private(set) var state = State.empty
    private var work: Task<State, any Error>?

    private(set) var editor: FileEditor?
    private(set) var drawing: DrawingEditor?
    /// Whichever of the two is open.
    var document: (any OpenDocument)? { editor ?? drawing }
    @ObservationIgnored let surroundings: EditorSurroundings
    @ObservationIgnored let prompts: any EditorPrompts
    /// The file that is open or being opened here.
    @ObservationIgnored private(set) var url: URL?
    /// Mentioned when the next file is open.
    @ObservationIgnored private var nextCopy: URL?

    init(surroundings: EditorSurroundings? = nil, prompts: (any EditorPrompts)? = nil) {
        self.surroundings = surroundings ?? .app
        self.prompts = prompts ?? AlertPrompts()
    }

    enum Sheet: String, Identifiable {
        case review, restore
        var id: String { rawValue }
    }

    var sheet: Sheet?
    /// The SQL statements that were carried out in this window, oldest first.
    private(set) var history: [ExecutedSQL] = []
    /// The editor before the file was read again. The next one continues with its filter and SQL pane.
    @ObservationIgnored private var refreshed: FileEditor?

    #if os(macOS)
        /// Whether the window of this file still has to become a tab.
        @ObservationIgnored var wantsTab = false
    #endif

    /// Goes up when the filter should get the keyboard.
    private(set) var filterRequests = 0

    func focusFilter() { filterRequests += 1 }

    /// Takes over a value that is still being typed first, so that it is in the list.
    func show(_ sheet: Sheet) { if document?.finishTyping() == true { self.sheet = sheet } }

    func open(_ url: URL, encoding: TextEncoding? = nil) {
        #if os(macOS)
            // Two windows with the same file would only get in each other's way.
            if let other = OpenWindows.model(showing: url), other !== self { OpenWindows.window(of: other)?.makeKeyAndOrderFront(nil); return }
        #endif
        if url != self.url { refreshed = nil }
        leaveFile { model in model.load(url, encoding: encoding, unsaved: .ask) }
    }

    fileprivate enum Unsaved { case ask, restore, discard }

    private func load(_ url: URL, encoding: TextEncoding?, unsaved: Unsaved) {
        let storage = surroundings.storage
        start("Opening \(url.lastPathComponent)…", url: url) {
            let recovery = storage.recovery(of: url)
            if recovery.exists {
                switch unsaved {
                case .ask: return .unsavedChanges(url)
                case .restore: return try Self.recover(url, from: recovery)
                case .discard: try recovery.remove()
                }
            }
            return try Self.load(url, encoding: encoding)
        }
    }

    private nonisolated static func recover(_ url: URL, from recovery: RecoveryFolder) throws -> State {
        let access = FileAccess(url), start = ContinuousClock.now
        func editing<Session: DocumentSession>() throws -> Editing<Session> {
            let session: Session = try recovery.session(memory: SystemMemory.memoryGuard)
            let onDisk = try session.savedBytes(memory: SystemMemory.memoryGuard)
            return Editing(session: session, onDisk: onDisk, access: access, isRecovered: true)
        }
        do {
            if DrawingData.isDrawing(fileName: url.lastPathComponent) { return try .drawing(opened(editing())) }
            let editing: Editing<EditSession> = try editing()
            return .shown(opened(editing.session.current.original, start: start, editing: editing))
        } catch is CancellationError { throw CancellationError() } catch {
            throw OpenProblem.unsupported("The unsaved changes of \(url.lastPathComponent) could not be read. Open the file again to discard them.")
        }
    }

    private nonisolated static func opened(_ editing: Editing<DrawingSession>) -> OpenedDrawing {
        OpenedDrawing(name: editing.access.url.lastPathComponent, data: editing.session.data, editing: editing)
    }

    /// Reads the file again. The filter and the SQL pane stay.
    /// - Parameter keepsUnsaved: whether changes that are still kept from an earlier time are offered.
    func readAgain(after old: FileEditor?, keepsUnsaved: Bool = true) {
        guard let url else { return }
        refreshed = old ?? refreshed
        load(url, encoding: refreshed?.session.current.original.encoding, unsaved: keepsUnsaved ? .ask : .discard)
    }

    /// Asks about unsaved changes, closes the open file and continues.
    func leaveFile(then next: @escaping @MainActor (ViewerModel) -> Void) {
        guard let editor = document else { next(self); return }
        if editor.isSettled, editor.finishTyping(), editor.isSettled { next(self); return }
        Task {
            guard await editor.mayClose() else { return }
            await editor.release()
            next(self)
        }
    }

    private func noteOpened(_ url: URL) {
        switch state {
        case .shown, .drawing: surroundings.noteOpened(url)
        default: break
        }
    }

    private func startEditing() {
        switch state {
        case let .shown(opened): startEditing(opened.editing, encoding: opened.file.encoding)
        case let .drawing(opened):
            let editing = opened.editing
            let new = DrawingEditor(
                editing.session, onDisk: editing.onDisk, access: editing.access, isRecovered: editing.isRecovered, surroundings: surroundings,
                prompts: prompts,
            )
            connect(new, encoding: nil)
            drawing = new
        default: break
        }
    }

    private func connect(_ new: DocumentEditor<some Any>, encoding: TextEncoding?) {
        let url = new.access.url
        new.reopen = { [weak self] copy in
            self?.nextCopy = copy
            self?.load(url, encoding: encoding, unsaved: .discard)
        }
        if let nextCopy { new.tellAboutCopy(nextCopy) }
        nextCopy = nil
    }

    private func startEditing(_ editing: Editing<EditSession>, encoding: TextEncoding) {
        let new = FileEditor(
            editing.session, onDisk: editing.onDisk, access: editing.access, isRecovered: editing.isRecovered, surroundings: surroundings, prompts: prompts,
        )
        connect(new, encoding: encoding)
        #if os(macOS)
            new.recordSQL = { [weak self] statement, outcome in
                guard let self else { return }
                history = (history + [ExecutedSQL(time: surroundings.now(), statement: statement, outcome: outcome)]).suffix(ExecutedSQL.kept)
            }
        #endif
        if let refreshed { new.takeOver(refreshed) }
        refreshed = nil
        editor = new
    }

    /// Makes the 1-million-row test file and opens it like any other file.
    func openSample(_ format: SampleFile.Format, rows: Int = 1_000_000) {
        leaveFile { $0.makeSample(format, rows: rows) }
    }

    private func makeSample(_ format: SampleFile.Format, rows: Int) {
        // A folder of its own, so that a second window does not write over a test file that is open.
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let url = folder.appending(path: format == .csv ? "Test.csv" : "Test.json")
        start("Making a test file of \(rows.formatted()) rows…", url: url, isUsersFile: false) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data().write(to: url)
            let handle = try FileHandle(forWritingTo: url)
            try SampleFile(format, rows: rows).write { piece in
                try Task.checkCancellation()
                try autoreleasepool { try handle.write(contentsOf: piece) }
            }
            try handle.close()
            return try Self.load(url, encoding: nil)
        }
    }

    func cancel() { work?.cancel() }

    /// - Parameter isUsersFile: false for a test file, which is not worth remembering.
    private func start(_ message: String, url: URL, isUsersFile: Bool = true, _ body: @escaping @Sendable () throws -> State) {
        work?.cancel()
        state = .loading(message)
        close(for: url)
        let task = Task.detached(priority: .userInitiated) { try body() }
        work = task
        Task {
            let result = await task.result
            guard work == task else { return } // another file was opened meanwhile
            work = nil
            switch result {
            case let .success(loaded): state = loaded
            case .failure(is CancellationError): state = .empty
            case let .failure(OpenProblem.encodingUnclear(candidates)): state = .choosingEncoding(url, candidates)
            case let .failure(error): state = .failed(error.userMessage)
            }
            startEditing()
            if isUsersFile, case .success = result { noteOpened(url) }
        }
    }

    /// Nothing of the last file is left when the next one is opened.
    private func close(for next: URL) {
        editor = nil
        drawing = nil
        sheet = nil
        url = next
    }

    private nonisolated static func load(_ url: URL, encoding: TextEncoding?) throws -> State {
        let name = url.lastPathComponent
        let kind = DataFile.Kind(fileName: name)
        guard kind != nil || DrawingData.isDrawing(fileName: name) else {
            throw OpenProblem.unsupported("DevData opens CSV, JSON and JSONC files, and DevDraw drawings.")
        }
        let access = FileAccess(url)
        let start = ContinuousClock.now
        guard let bytes = try DiskFile(url).contents(memory: SystemMemory.memoryGuard) else { throw CocoaError(.fileReadNoSuchFile) }
        guard let kind else {
            return try .drawing(opened(.init(session: DrawingSession(bytes: bytes), onDisk: bytes, access: access, isRecovered: false)))
        }
        let file = try DataFile(bytes: bytes, options: .init(kind: kind, encoding: encoding), memory: SystemMemory.memoryGuard)
        return .shown(opened(file, start: start, editing: .init(session: EditSession(file), onDisk: bytes, access: access, isRecovered: false)))
    }

    private nonisolated static func opened(_ file: DataFile, start: ContinuousClock.Instant, editing: Editing<EditSession>) -> Opened {
        Opened(name: editing.access.url.lastPathComponent, file: file, seconds: seconds(since: start), memory: SystemMemory.used(), editing: editing)
    }

    private nonisolated static func seconds(since start: ContinuousClock.Instant) -> Double {
        let time = (ContinuousClock.now - start).components
        return Double(time.seconds) + Double(time.attoseconds) / 1e18
    }
}

extension ViewerModel {
    /// Whether another file can take this window without anything getting lost.
    var isUnused: Bool {
        switch state {
        case .empty, .failed: true
        default: false
        }
    }

    /// Continues with the changes that were not saved the last time.
    func continueUnsavedChanges(of url: URL) { load(url, encoding: nil, unsaved: .restore) }
    func discardUnsavedChanges(of url: URL) { load(url, encoding: nil, unsaved: .discard) }

    /// Opens a file that a link or a drawing names. The user is asked for its folder if the app has no access to it yet.
    func openNamed(_ url: URL) {
        work?.cancel()
        work = nil
        state = .loading("Opening \(url.lastPathComponent)…")
        close(for: url)
        Task {
            do {
                try await surroundings.folders.reach(url, asking: prompts)
                open(url)
            } catch { state = .failed(error.userMessage) }
        }
    }

    func fail(_ message: String) { if isUnused { state = .failed(message) } }

    #if os(iOS)
        /// A link can come from any app, so it only opens a file, and only one that the user has given access to. One file is open at a time.
        func receive(link: URL) {
            do throws(OpenLink.Problem) {
                let file = try URL(filePath: OpenLink(link).path)
                // A file that is open already stays as it is.
                if document != nil, url?.resolvingSymlinksInPath() == file.resolvingSymlinksInPath() { return }
                leaveFile { $0.openNamed(file) }
            } catch {
                if let document { document.message = error.message } else { fail(error.message) }
            }
        }
    #endif
}
