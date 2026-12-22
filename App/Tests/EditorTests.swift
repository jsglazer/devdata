#if os(macOS)
    @testable import DevData
    import DevDataCore
    import DevDataFiles
    import DevStyleKit
    import SwiftUI
    import Testing

    /// Gives the next prepared answer, and notes what was asked.
    @MainActor
    final class TestPrompts: EditorPrompts {
        var closing: ClosingAnswer = .cancel
        var conflict: ConflictAnswer = .cancel
        var chosenFolder: URL?
        private(set) var asked: [String] = []

        nonisolated init() {}
        func saveBeforeClosing(_: String) async -> ClosingAnswer { asked.append("closing"); return closing }
        func versionToKeep(_: String, isMissing: Bool) async -> ConflictAnswer { asked.append(isMissing ? "missing" : "changed"); return conflict }
        func folder(for file: URL) async -> URL? { asked.append("folder of \(file.lastPathComponent)"); return chosenFolder }
    }

    extension FileEditor {
        /// An editor without a file on disk.
        convenience init(testing file: DataFile) {
            let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            self.init(
                EditSession(file), onDisk: file.bytes, access: FileAccess(folder.appending(path: "none.csv")), isRecovered: false,
                surroundings: .init(storage: AppFolders(folder), now: { Date(timeIntervalSince1970: 0) }), prompts: TestPrompts(),
            )
        }
    }

    /// The Mac editor with real files, always in a new temporary folder.
    @MainActor
    final class EditorTests {
        let folder = FileManager.default.temporaryDirectory.appending(path: "devdata-\(UUID().uuidString)")
        let prompts = TestPrompts()
        private let theme = DSTheme.builtinDefault(.light)
        let old = "a,b\r\n1,x\r\n2,\"two\r\nlines\"\r\n3,z\r\n"
        var file: URL { folder.appending(path: "data.csv") }
        var surroundings: EditorSurroundings { .init(
            storage: AppFolders(folder.appending(path: "App")),
            now: { Date(timeIntervalSince1970: 1_800_000_000) },
        ) }

        init() throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try write(old)
        }

        deinit { try? FileManager.default.removeItem(at: folder) }

        func write(_ text: String) throws { try Data(text.utf8).write(to: file) }
        func disk() throws -> String { try String(contentsOf: file, encoding: .utf8) }

        func settle(_ model: ViewerModel) async throws {
            for _ in 0 ..< 2000 { if case .loading = model.state { try await Task.sleep(for: .milliseconds(5)) } }
        }

        func open() async throws -> (model: ViewerModel, editor: FileEditor) {
            let model = ViewerModel(surroundings: surroundings, prompts: prompts)
            model.open(file)
            try await settle(model)
            return try (model, #require(model.editor))
        }

        // MARK: Saving

        @Test func changesAreSavedOnlyOnSaveAndExactly() async throws {
            let (_, editor) = try await open()
            #expect(editor.set(editor.row(0), column: 1, to: "new"))
            editor.deleteRows([2])
            await editor.keepingSettled()
            #expect(try disk() == old, "Nothing is written before Save")
            #expect(await editor.save())
            #expect(try disk() == "a,b\r\n1,new\r\n2,\"two\r\nlines\"\r\n")
            #expect(!editor.session.isDirty)
            editor.undo(); editor.undo()
            #expect(await editor.save())
            #expect(try disk() == old)
            #expect(try editor.backups.versions().count == 2 && prompts.asked.isEmpty)
        }

        @Test func myVersionCanWin() async throws {
            let (_, editor) = try await open()
            #expect(editor.set(editor.row(0), column: 0, to: "mine"))
            try write("a,b\ntheirs,x\n")
            #expect(await !editor.save(), "Cancelled")
            #expect(try disk() == "a,b\ntheirs,x\n" && editor.session.isDirty)
            prompts.conflict = .mine
            #expect(await editor.save())
            #expect(try disk().contains("mine"))
            #expect(prompts.asked == ["changed", "changed"])
            #expect(editor.copy?.lastPathComponent == "data (conflict 20270115T080000Z).csv" && editor.message?.contains("conflict") == true)
            #expect(try String(contentsOf: folder.appending(path: "data (conflict 20270115T080000Z).csv"), encoding: .utf8) == "a,b\ntheirs,x\n")
        }

        @Test func theOtherVersionCanWin() async throws {
            let (model, editor) = try await open()
            #expect(editor.set(editor.row(0), column: 0, to: "mine"))
            try write("a,b\ntheirs,x\n")
            prompts.conflict = .other
            #expect(await !editor.save())
            try await settle(model)
            let new = try #require(model.editor)
            #expect(new !== editor && new.session.current.text(new.row(0), column: 0) == "theirs" && !new.session.isDirty)
            #expect(new.message?.contains("conflict") == true)
            #expect(try disk() == "a,b\ntheirs,x\n")
            #expect(try String(contentsOf: folder.appending(path: "data (conflict 20270115T080000Z).csv"), encoding: .utf8).contains("mine"))
        }

        @Test func anEarlierVersionComesBack() async throws {
            let (model, editor) = try await open()
            #expect(editor.set(editor.row(0), column: 0, to: "9"))
            #expect(await editor.save())
            let version = try #require(editor.backups.versions().first)
            editor.undo()
            #expect(await !editor.restore(version), "Not with unsaved changes")
            editor.redo()
            #expect(await editor.restore(version))
            try await settle(model)
            #expect(try disk() == old)
            #expect(model.editor !== editor && model.editor.map { $0.session.current.text($0.row(0), column: 0) } == "1")
        }

        // MARK: Closing and crashes

        @Test func openingAnotherFileAsksFirst() async throws {
            let (model, editor) = try await open()
            let other = folder.appending(path: "other.csv")
            try Data("q\n1\n".utf8).write(to: other)
            #expect(editor.set(editor.row(0), column: 0, to: "9"))
            model.open(other)
            for _ in 0 ..< 400 where prompts.asked.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
            #expect(prompts.asked == ["closing"] && model.editor === editor && editor.session.isDirty)
            prompts.closing = .save
            model.open(other)
            for _ in 0 ..< 400 where model.editor?.name != "other.csv" { try await Task.sleep(for: .milliseconds(5)) }
            #expect(model.editor?.name == "other.csv")
            #expect(try disk().contains("9,x"))
        }

        @Test(arguments: [true, false]) func unsavedChangesAreOfferedAgain(restores: Bool) async throws {
            var editor: FileEditor? = try await open().editor
            let row = try #require(editor?.row(0))
            #expect(editor?.set(row, column: 0, to: "kept") == true)
            await editor?.keepingSettled()
            editor = nil // as if the app had crashed

            let model = ViewerModel(surroundings: surroundings, prompts: prompts)
            model.open(file)
            try await settle(model)
            guard case .unsavedChanges(file) = model.state else { Issue.record("\(model.state)"); return }
            if restores { model.continueUnsavedChanges(of: file) } else { model.discardUnsavedChanges(of: file) }
            try await settle(model)
            let again = try #require(model.editor)
            #expect(again.session.current.text(again.row(0), column: 0) == (restores ? "kept" : "1"))
            #expect(again.session.isDirty == restores)
            #expect(try disk() == old)
            if restores {
                #expect(await again.save())
                await again.keepingSettled()
                #expect(try disk().contains("kept"))
            }
            #expect(try surroundings.storage.filesWithUnsavedChanges().isEmpty)
        }

        @Test func aChangeOnDiskAfterACrashIsNoticed() async throws {
            let editor = try await open().editor
            #expect(editor.set(editor.row(0), column: 0, to: "kept"))
            await editor.keepingSettled()
            try write("a,b\ntheirs,x\n")
            let model = ViewerModel(surroundings: surroundings, prompts: prompts)
            model.continueUnsavedChanges(of: file)
            try await settle(model)
            #expect(try await !#require(model.editor).save())
            #expect(prompts.asked == ["changed"])
            #expect(try disk() == "a,b\ntheirs,x\n")
        }

        @Test func aWindowWithUnsavedChangesAsksBeforeItCloses() async throws {
            let (model, editor) = try await open()
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 400), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: ViewerScreen(model: model).devStyle(AppStyle.store, requested: nil))
            window.orderFront(nil)
            #expect(editor.set(editor.row(0), column: 0, to: "9"))
            for _ in 0 ..< 400 where !window.isDocumentEdited { try await Task.sleep(for: .milliseconds(5)) }
            #expect(window.isDocumentEdited && window.delegate is CloseGuard)
            // The menu bar works on the window in front.
            NotificationCenter.default.post(name: NSWindow.didBecomeMainNotification, object: window)
            #expect(FrontWindow.shared.model === model)
            window.performClose(nil)
            for _ in 0 ..< 400 where prompts.asked.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
            #expect(prompts.asked == ["closing"] && window.isVisible)
            // For looking at: the filter, the table and the status bar.
            editor.setFilter(.init(pattern: "[xz]"))
            await editor.filterSettled()
            try await Task.sleep(for: .milliseconds(300))
            let view = try #require(window.contentView), image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: image)
            try Attachment.record(Array(#require(image.representation(using: .png, properties: [:]))), named: "editor.png")
            prompts.closing = .discard
            window.performClose(nil)
            for _ in 0 ..< 400 where window.isVisible { try await Task.sleep(for: .milliseconds(5)) }
            #expect(!window.isVisible && FrontWindow.shared.model !== model)
            #expect(try disk() == old && surroundings.storage.filesWithUnsavedChanges().isEmpty)
        }

        /// Files from the Finder: into an unused window, never over an open file, and not twice.
        @Test func filesFromTheFinderGetTheirOwnWindows() async throws {
            let other = folder.appending(path: "other.csv")
            try Data("q\n1\n".utf8).write(to: other)
            func window(_ model: ViewerModel) -> NSWindow {
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.orderFront(nil)
                OpenWindows.add(model, window)
                return window
            }
            let incoming = IncomingFiles()
            let first = ViewerModel(surroundings: surroundings, prompts: prompts), second = ViewerModel(surroundings: surroundings, prompts: prompts)
            var windows: [NSWindow] = [], made = 0
            defer { windows.forEach { $0.close() } }
            incoming.makeWindow = { made += 1 }
            // Before the launch is complete a file has to wait. The app's own window of this test run would take it otherwise.
            for model in OpenWindows.models { OpenWindows.window(of: model)?.orderOut(nil) }
            incoming.receive([file])
            #expect(made == 0)
            incoming.launched()
            #expect(made == 1)
            windows.append(window(first))
            incoming.openWaitingFile(in: first)
            // The second file arrives while the first is still loading.
            incoming.receive([other])
            #expect(made == 2)
            windows.append(window(second))
            incoming.openWaitingFile(in: second)
            try await settle(first)
            try await settle(second)
            #expect(first.editor?.name == "data.csv" && second.editor?.name == "other.csv")
            let editor = try #require(first.editor)
            #expect(editor.set(editor.row(0), column: 0, to: "9"))
            incoming.receive([file, other])
            #expect(made == 2 && first.editor === editor && editor.session.isDirty && prompts.asked.isEmpty, "An open file is not read again")
        }

        @Test func openedFilesAreRememberedButNotRefusedOnes() async throws {
            final class Noted { var names: [String] = [] }
            let noted = Noted(), bad = folder.appending(path: "bad.csv")
            try Data("a,b\n1\n".utf8).write(to: bad)
            var surroundings = surroundings
            surroundings.noteOpened = { noted.names.append($0.lastPathComponent) }
            let model = ViewerModel(surroundings: surroundings, prompts: prompts)
            for url in [bad, file] { model.open(url); try await settle(model) }
            model.openSample(.csv, rows: 10)
            try await settle(model)
            #expect(noted.names == ["data.csv"])
            let urls = ["/x/a.csv", "/x/b.csv", "/y/a.csv"].map { URL(filePath: $0) }
            #expect(RecentFiles.titles(urls) == ["a.csv — /x", "b.csv", "a.csv — /y"])
        }

        // MARK: Filter

        @Test func rowsKeepTheirNumbersInAFilteredTable() async throws {
            let (_, editor) = try await open()
            editor.setFilter(.init(pattern: "^[23]$"))
            await editor.filterSettled()
            #expect((0 ..< editor.shownCount).map(editor.number) == [2, 3])
            editor.addRow(below: 0)
            #expect((0 ..< editor.shownCount).map(editor.number) == [2, 3, 4], "The new row is shown although it does not match")
            #expect(editor.jump?.row == 1)
            editor.deleteRows([0])
            #expect((0 ..< editor.shownCount).map(editor.number) == [2, 3])
            #expect(editor.session.current.text(editor.row(1), column: 0) == "3")
            editor.undo()
            await editor.filterSettled()
            #expect((0 ..< editor.shownCount).map(editor.number) == [2, 4])
            editor.setFilter(.init(pattern: "("))
            await editor.filterSettled()
            #expect(editor.filterProblem != nil && editor.shownCount == 2, "The table stays as it is")
            editor.setFilter(.init())
            #expect(editor.shownCount == 4)
        }
    }

    /// Typing in a cell of the real grid.
    extension EditorTests {
        private func grid(_ editor: FileEditor) -> (GridController, NSWindow) {
            let controller = GridController()
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = controller.scrollView
            controller.show(editor, theme: theme, jump: nil)
            return (controller, window)
        }

        @Test func openingACellWithoutTypingChangesNothing() async throws {
            let (_, editor) = try await open()
            let (controller, _) = grid(editor)
            controller.edit(row: 1, column: 1)
            let typing = try #require(controller.typing)
            #expect(Array(typing.textView.string.utf8) == Array("two\r\nlines".utf8))
            #expect(typing.finish() && !editor.session.isDirty && controller.typing == nil)
        }

        @Test func typedTextIsTakenOverExactly() async throws {
            let (_, editor) = try await open()
            let (controller, window) = grid(editor)
            controller.edit(row: 1, column: 1)
            let view = try #require(controller.typing?.textView)
            #expect(window.firstResponder === view)
            view.setSelectedRange(NSRange(location: 3, length: 0))
            for key in "\"it's\" -- ... (c) http://a.b e\u{301}" { view.insertText(String(key), replacementRange: view.selectedRange()) }
            view.doCommand(by: #selector(NSResponder.insertNewlineIgnoringFieldEditor))
            view.doCommand(by: #selector(NSResponder.insertTab))
            let text = try #require(editor.session.current.text(editor.row(1), column: 1))
            #expect(Array(text.utf8) == Array("two\"it's\" -- ... (c) http://a.b e\u{301}\n\r\nlines".utf8))
            // Tab went to the first cell of the next row. Escape leaves it alone.
            controller.typing?.textView.string = "no"
            controller.typing?.textView.doCommand(by: #selector(NSResponder.cancelOperation))
            #expect(controller.typing == nil && editor.session.current.text(editor.row(2), column: 0) == "3")
        }

        @Test func aRefusedTextStaysOpenAndStopsSaving() async throws {
            let json = try DataFile(bytes: Array(#"[{"n": 1, "z": {}}]"#.utf8), options: .init(kind: .json))
            let editor = FileEditor(testing: json)
            let (controller, window) = grid(editor)
            controller.edit(row: 0, column: 0)
            let view = try #require(controller.typing?.textView)
            view.string = "x"
            view.doCommand(by: #selector(NSResponder.insertNewline))
            #expect(controller.typing != nil && editor.message?.contains("not a number") == true)
            #expect(!window.makeFirstResponder(controller.table), "The focus stays where the problem is")
            #expect(await !editor.save())
            view.string = "2"
            view.doCommand(by: #selector(NSResponder.insertNewline))
            #expect(controller.typing == nil && editor.session.isDirty)
            editor.message = nil
            controller.edit(row: 0, column: 1)
            #expect(controller.typing == nil && editor.message != nil, "An object is refused before anything is typed")
        }

        /// The text belongs to the row it was typed in, even if a search moves the rows meanwhile.
        @Test func typingDuringASearchChangesTheRightRow() async throws {
            let (_, editor) = try await open()
            let (controller, _) = grid(editor)
            editor.setFilter(.init(pattern: "z"), delay: .milliseconds(50))
            controller.edit(row: 0, column: 0)
            controller.typing?.textView.string = "typed"
            await editor.filterSettled()
            #expect(controller.typing == nil && editor.shownCount == 1)
            #expect((0 ..< 3).map { editor.session.current.text(editor.session.current.row(at: $0), column: 0) } == ["typed", "2", "3"])
        }

        private func press(_ key: String, in window: NSWindow) throws {
            try window.firstResponder?.keyDown(with: #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0,
            )))
        }

        @Test func theKeyboardEditsAndDeletes() async throws {
            let (_, editor) = try await open()
            let (controller, window) = grid(editor)
            window.makeFirstResponder(controller.table)
            controller.table.selectRowIndexes([0], byExtendingSelection: false)
            try press("\r", in: window)
            let view = try #require(controller.typing?.textView)
            view.insertText("typed", replacementRange: NSRange(location: 0, length: 1))
            // Undo while typing belongs to the typed text and not to the table.
            #expect(view.tryToPerform(Selector(("undo:")), with: nil))
            #expect(view.string == "1" && !editor.session.canUndo)
            view.doCommand(by: #selector(NSResponder.cancelOperation))
            #expect(window.firstResponder === controller.table)
            controller.table.selectRowIndexes([0, 2], byExtendingSelection: false)
            try press("\u{7F}", in: window)
            #expect(editor.shownCount == 1 && editor.session.current.text(editor.row(0), column: 0) == "2")
            editor.undo()
            #expect(editor.shownCount == 3 && !editor.session.isDirty)
        }

        @Test func savingTakesOverWhatIsBeingTyped() async throws {
            let (_, editor) = try await open()
            let (controller, _) = grid(editor)
            controller.edit(row: 0, column: 0)
            controller.typing?.textView.string = "typed"
            #expect(await editor.save())
            #expect(try disk().contains("typed,x"))
        }
    }
#endif
