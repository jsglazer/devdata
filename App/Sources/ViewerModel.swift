import DevDataCore
import DevDataDrawings
import DevDataFiles
import DevDataSamples
import Foundation
import Observation

/// Opens files in the background and holds the one that is shown. On the Mac an opened file also gets an editor.
@MainActor @Observable
final class ViewerModel {
    struct Opened: Sendable {
        let name: String
        let file: DataFile
        let seconds: Double
        /// Memory of the whole app after opening, and the most it used.
        let memory: (now: Int, peak: Int)?
        #if os(macOS)
            let editing: Editing
        #endif
    }

    #if os(macOS)
        /// What an editor starts with.
        struct Editing: Sendable {
            let session: EditSession
            /// What the disk held last.
            let onDisk: [UInt8]
            let access: FileAccess
            let isRecovered: Bool
        }
    #endif

    enum State: Sendable {
        case empty
        case loading(String)
        case shown(Opened)
        case drawing(name: String, DrawingData)
        case choosingEncoding(URL, [TextEncoding])
        #if os(macOS)
            /// Changes from the last time were not saved.
            case unsavedChanges(URL)
        #endif
        case failed(String)
    }

    private(set) var state = State.empty
    private var work: Task<State, any Error>?

    #if os(macOS)
        private(set) var editor: FileEditor?
        @ObservationIgnored let surroundings: EditorSurroundings
        @ObservationIgnored let prompts: any EditorPrompts
        /// The file that is open or being opened here.
        @ObservationIgnored private(set) var url: URL?
        /// Mentioned when the next file is open.
        @ObservationIgnored private var nextCopy: URL?

        init(surroundings: EditorSurroundings = .app, prompts: (any EditorPrompts)? = nil) {
            self.surroundings = surroundings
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

        /// Whether the window of this file still has to become a tab.
        @ObservationIgnored var wantsTab = false

        /// Goes up when the filter should get the keyboard.
        private(set) var filterRequests = 0

        func focusFilter() { filterRequests += 1 }

        /// Takes over a value that is still being typed first, so that it is in the list.
        func show(_ sheet: Sheet) { if editor?.finishTyping() == true { self.sheet = sheet } }

        /// Whether another file can take this window without anything getting lost.
        var isUnused: Bool {
            switch state {
            case .empty, .failed: true
            default: false
            }
        }

        func open(_ url: URL, encoding: TextEncoding? = nil) {
            // Two windows with the same file would only get in each other's way.
            if let other = OpenWindows.model(showing: url), other !== self { OpenWindows.window(of: other)?.makeKeyAndOrderFront(nil); return }
            if url != self.url { refreshed = nil }
            leaveFile { model in model.load(url, encoding: encoding, unsaved: .ask) }
        }

        /// Continues with the changes that were not saved the last time.
        func continueUnsavedChanges(of url: URL) { load(url, encoding: nil, unsaved: .restore) }
        func discardUnsavedChanges(of url: URL) { load(url, encoding: nil, unsaved: .discard) }

        private enum Unsaved { case ask, restore, discard }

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
            do {
                let session = try recovery.session(memory: SystemMemory.memoryGuard)
                let onDisk = try session.savedBytes(memory: SystemMemory.memoryGuard)
                return .shown(opened(
                    session.current.original,
                    start: start,
                    editing: .init(session: session, onDisk: onDisk, access: access, isRecovered: true),
                ))
            } catch is CancellationError { throw CancellationError() } catch {
                throw OpenProblem.unsupported("The unsaved changes of \(url.lastPathComponent) could not be read. Open the file again to discard them.")
            }
        }

        /// Reads the file again. The filter and the SQL pane stay.
        func readAgain(after old: FileEditor?) {
            guard let url else { return }
            refreshed = old ?? refreshed
            load(url, encoding: refreshed?.session.current.original.encoding, unsaved: old == nil ? .ask : .discard)
        }

        /// Asks about unsaved changes, closes the open file and continues.
        private func leaveFile(then next: @escaping @MainActor (ViewerModel) -> Void) {
            guard let editor else { next(self); return }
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
            guard case let .shown(opened) = state, opened.file.hasTable else { return }
            let editing = opened.editing, url = editing.access.url
            let new = FileEditor(
                editing.session, onDisk: editing.onDisk, access: editing.access, isRecovered: editing.isRecovered, surroundings: surroundings, prompts: prompts,
            )
            new.reopen = { [weak self] copy in
                self?.nextCopy = copy
                self?.load(url, encoding: opened.file.encoding, unsaved: .discard)
            }
            if let nextCopy { new.tellAboutCopy(nextCopy) }
            nextCopy = nil
            new.recordSQL = { [weak self] statement, outcome in
                guard let self else { return }
                history = (history + [ExecutedSQL(time: surroundings.now(), statement: statement, outcome: outcome)]).suffix(ExecutedSQL.kept)
            }
            if let refreshed { new.takeOver(refreshed) }
            refreshed = nil
            editor = new
        }
    #else
        func open(_ url: URL, encoding: TextEncoding? = nil) {
            start("Opening \(url.lastPathComponent)…", url: url) { try Self.load(url, encoding: encoding) }
        }
    #endif

    /// Makes the 1-million-row test file and opens it like any other file.
    func openSample(_ format: SampleFile.Format, rows: Int = 1_000_000) {
        #if os(macOS)
            leaveFile { $0.makeSample(format, rows: rows) }
        #else
            makeSample(format, rows: rows)
        #endif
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
        #if os(macOS)
            editor = nil
            sheet = nil
            self.url = url
        #endif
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
            case let .failure(problem as OpenProblem): state = .failed(problem.message)
            case let .failure(error): state = .failed(error.localizedDescription)
            }
            #if os(macOS)
                startEditing()
                if isUsersFile, case .success = result { noteOpened(url) }
            #endif
        }
    }

    private nonisolated static func load(_ url: URL, encoding: TextEncoding?) throws -> State {
        let name = url.lastPathComponent
        let kind = DataFile.Kind(fileName: name)
        guard kind != nil || DrawingData.isDrawing(fileName: name) else {
            throw OpenProblem.unsupported("DevData opens CSV, JSON and JSONC files, and DevDraw drawings.")
        }
        #if os(macOS)
            let access = FileAccess(url)
        #else
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        #endif
        let start = ContinuousClock.now
        guard let bytes = try DiskFile(url).contents(memory: SystemMemory.memoryGuard) else { throw CocoaError(.fileReadNoSuchFile) }
        guard let kind else { return try .drawing(name: name, DrawingData(bytes: bytes)) }
        let file = try DataFile(bytes: bytes, options: .init(kind: kind, encoding: encoding), memory: SystemMemory.memoryGuard)
        #if os(macOS)
            return .shown(opened(file, start: start, editing: .init(session: EditSession(file), onDisk: bytes, access: access, isRecovered: false)))
        #else
            let seconds = Self.seconds(since: start)
            return .shown(Opened(name: name, file: file, seconds: seconds, memory: SystemMemory.used()))
        #endif
    }

    #if os(macOS)
        private nonisolated static func opened(_ file: DataFile, start: ContinuousClock.Instant, editing: Editing) -> Opened {
            Opened(name: editing.access.url.lastPathComponent, file: file, seconds: seconds(since: start), memory: SystemMemory.used(), editing: editing)
        }
    #endif

    private nonisolated static func seconds(since start: ContinuousClock.Instant) -> Double {
        let time = (ContinuousClock.now - start).components
        return Double(time.seconds) + Double(time.attoseconds) / 1e18
    }
}
