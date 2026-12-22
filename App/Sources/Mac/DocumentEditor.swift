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
        /// A folder that a file is in, because the app has no access to it yet. Nil if the user does not want that.
        func folder(for file: URL) async -> URL?
    }

    enum ClosingAnswer: Sendable { case save, discard, cancel }
    enum ConflictAnswer: Sendable { case mine, other, cancel }

    /// The app's own surroundings, so that tests can use a temporary folder and a fixed time.
    struct EditorSurroundings: Sendable {
        let storage: AppFolders
        let now: @Sendable () -> Date
        /// Called with each file the user opened.
        var noteOpened: @MainActor @Sendable (URL) -> Void
        let queries: QueryStore
        let folders: FolderAccess

        /// Without iCloud, unless a store is given that has it.
        @MainActor
        init(storage: AppFolders, now: @escaping @Sendable () -> Date, noteOpened: @escaping @MainActor @Sendable (URL) -> Void = { _ in },
             queries: QueryStore? = nil)
        {
            self.storage = storage
            self.now = now
            self.noteOpened = noteOpened
            self.queries = queries ?? QueryStore(local: storage.queries, cloud: { nil })
            folders = FolderAccess(storage.allowedFolders)
        }

        @MainActor static let app = {
            let storage = AppFolders(.applicationSupportDirectory.appending(path: "DevData"))
            return EditorSurroundings(
                storage: storage, now: { Date() }, noteOpened: { RecentFiles.shared.add($0) },
                queries: QueryStore(local: storage.queries, cloud: QueryStore.iCloudFolder),
            )
        }()
    }

    /// An open data file or drawing, for windows and menus.
    @MainActor
    protocol OpenDocument: AnyObject {
        var name: String { get }
        var access: FileAccess { get }
        var isDirty: Bool { get }
        var isSaving: Bool { get }
        var isSettled: Bool { get }
        var onDisk: [UInt8] { get }
        var message: String? { get set }
        var copy: URL? { get }
        var backups: BackupFolder { get }
        var finishTyping: () -> Bool { get }

        func closeMessage()
        func save() async -> Bool
        func restore(_ version: BackupFolder.Version) async -> Bool
        func mayClose() async -> Bool
        func release() async
        func undo()
        func redo()
        /// The disk still holds what was read. Whatever depends on the content is brought up to date.
        func refreshed()
    }

    /// What every open file on the Mac has: saving, choosing between two versions, closing, and keeping unsaved changes for after a crash.
    @MainActor @Observable
    class DocumentEditor<Session: DocumentSession> {
        private(set) var session: Session
        /// Goes up with every change.
        private(set) var revision = 0
        private(set) var isSaving = false
        /// Something the user has to know.
        var message: String?
        /// The version that lost in a conflict, while the message about it is shown.
        private(set) var copy: URL?

        /// Takes over a value that is still being typed. Returns false if it was refused and is still open.
        @ObservationIgnored var finishTyping: () -> Bool = { true }
        /// Opens the file again as it is on the disk, and then says where the copy of the lost version is, if there is one.
        @ObservationIgnored var reopen: (_ copy: URL?) -> Void = { _ in }

        @ObservationIgnored let access: FileAccess
        @ObservationIgnored let surroundings: EditorSurroundings
        @ObservationIgnored let prompts: any EditorPrompts
        @ObservationIgnored private let keeper: ChangeKeeper<Session>
        @ObservationIgnored private var keeping: Task<Void, Never>?
        @ObservationIgnored private var hasNewsToKeep = false
        @ObservationIgnored private var hasToldAboutKeeping = false
        /// What the disk held when the file was opened or saved last.
        @ObservationIgnored private(set) var onDisk: [UInt8]

        init(_ session: Session, onDisk: [UInt8], access: FileAccess, isRecovered: Bool, surroundings: EditorSurroundings, prompts: any EditorPrompts) {
            self.session = session
            self.onDisk = onDisk
            self.access = access
            self.surroundings = surroundings
            self.prompts = prompts
            keeper = ChangeKeeper(surroundings.storage.recovery(of: access.url), base: session.originalBytes, hasBase: isRecovered)
        }

        var name: String { access.url.lastPathComponent }
        var isDirty: Bool { session.isDirty }
        var backups: BackupFolder { surroundings.storage.backups(of: access.url) }

        /// The only way to change the session. Nil if nothing was changed; the user is told why.
        func change<Result>(_ body: (inout Session) throws -> Result) -> Result? {
            guard !isSaving else { return nil }
            do {
                let result = try body(&session)
                noteChange()
                keepChanges()
                return result
            } catch {
                message = error.userMessage
                return nil
            }
        }

        /// What is on screen has to be read again.
        func noteChange() { revision += 1 }

        // MARK: Saving

        /// Returns whether everything is saved.
        @discardableResult
        func save() async -> Bool {
            guard finishTyping(), !isSaving else { return false }
            guard session.isDirty else { return true }
            let snapshot = session.snapshot
            return await write { saver, expected in try saver.save(snapshot, over: expected) } whenSaved: { $0.session.markSaved(snapshot) }
        }

        /// Puts an earlier version back in place of the file. Only without unsaved changes.
        func restore(_ version: BackupFolder.Version) async -> Bool {
            guard finishTyping(), !isSaving, !session.isDirty else { return false }
            let backups = backups
            return await write { saver, expected in try saver.restore(backups.contents(of: version), over: expected) } whenSaved: { $0.reopen(nil) }
        }

        /// Nothing can be changed while this runs, so no change can be lost between a question and its answer.
        private func write(
            _ body: @escaping @Sendable (FileSaver, [UInt8]) throws -> SavedFile, whenSaved: (DocumentEditor) -> Void,
        ) async -> Bool {
            isSaving = true
            defer { isSaving = false }
            let expected = onDisk, saver = saver
            do {
                return try await finish(inBackground { try body(saver, expected) }, whenSaved)
            } catch let SaveProblem.conflict(state) where session.isDirty {
                return await resolve(state, saver: saver, expected: expected)
            } catch {
                message = error.userMessage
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
                    let saved = try await inBackground { try saver.saveKeepingDiskVersionAsCopy(snapshot, over: expected) }
                    return finish(saved) { $0.session.markSaved(snapshot) }
                case .other:
                    let copy = try await inBackground { try saver.keepEditsAsCopy(snapshot) }
                    await release()
                    reopen(URL(filePath: copy))
                    return false
                }
            } catch {
                message = error.userMessage
                return false
            }
        }

        private func finish(_ saved: SavedFile, _ whenSaved: (DocumentEditor) -> Void) -> Bool {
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

    /// Runs away from the main thread, and is cancelled together with the task that waits for it.
    nonisolated func inBackground<Result: Sendable>(_ body: @escaping @Sendable () throws -> Result) async throws -> Result {
        let work = Task.detached(priority: .userInitiated) { try body() }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }
#endif
