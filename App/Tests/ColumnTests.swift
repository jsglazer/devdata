#if os(macOS)
    @testable import DevData
    import DevDataCore
    import DevStyleKit
    import SwiftUI
    import Testing

    /// Inserting, deleting and moving columns in the real grid.
    extension EditorTests {
        private func columnGrid(_ editor: FileEditor) -> (show: () -> Void, controller: GridController, window: NSWindow) {
            let controller = GridController()
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = controller.scrollView
            let show = { controller.show(editor, theme: DSTheme.builtinDefault(.light), jump: nil) }
            show()
            return (show, controller, window)
        }

        private func titles(_ controller: GridController) -> [String] { controller.table.tableColumns.map(\.title) }

        private func choose(_ title: String, at place: Int, _ controller: GridController) throws {
            let menu = try #require(controller.headerMenu(at: place))
            let index = try #require(menu.items.firstIndex { $0.title == title })
            #expect(menu.items[index].isEnabled)
            menu.performActionForItem(at: index)
        }

        @Test func theHeaderMenuChangesTheColumns() async throws {
            let (_, editor) = try await open()
            let (show, controller, window) = columnGrid(editor)
            defer { window.close() }
            controller.table.tableColumns[1].width = 77
            try choose("Move Column Right", at: 1, controller)
            show()
            #expect(titles(controller) == ["#", "b", "a"] && controller.table.tableColumns[2].width == 77)
            #expect(controller.column == 1, "Return goes on editing the same column")
            let cell = controller.table.view(atColumn: 1, row: 0, makeIfNecessary: true) as? NSTableCellView
            #expect(cell?.textField?.stringValue == "x")
            #expect(controller.headerMenu(at: 0) == nil, "The row numbers are no column of the file")
            #expect(controller.headerMenu(at: 1)?.items.first { $0.title == "Move Column Left" }?.isEnabled == false)

            prompts.chosenName = "new"
            try choose("Insert Column Left…", at: 2, controller)
            for _ in 0 ..< 400 where editor.session.current.columnCount < 3 { try await Task.sleep(for: .milliseconds(5)) }
            show()
            #expect(titles(controller) == ["#", "b", "new", "a"] && controller.column == 1)
            controller.edit(row: 2, column: 1)
            controller.typing?.textView.string = "typed"
            // An open cell is taken over before the columns change.
            try choose("Delete Column “b”", at: 1, controller)
            show()
            #expect(controller.typing == nil && titles(controller) == ["#", "new", "a"])
            #expect(await editor.save())
            #expect(try disk() == "new,a\r\n,1\r\n,2\r\ntyped,3\r\n")
            for _ in 0 ..< 4 { editor.undo() }
            show()
            #expect(titles(controller) == ["#", "a", "b"])
            #expect(await editor.save())
            #expect(try disk() == old)
        }

        @Test func theNameIsTakenAsTypedAndCannotBeBlank() throws {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let field = NameField(frame: NSRect(x: 0, y: 0, width: 230, height: 24)), button = NSButton()
            window.contentView?.addSubview(field)
            field.button = button
            #expect(!button.isEnabled && window.makeFirstResponder(field))
            let editor = try #require(field.currentEditor() as? NSTextView)
            #expect(!editor.isAutomaticQuoteSubstitutionEnabled && !editor.isAutomaticTextReplacementEnabled)
            editor.insertText(" ", replacementRange: editor.selectedRange())
            #expect(!button.isEnabled)
            editor.insertText("\"a\"", replacementRange: editor.selectedRange())
            #expect(button.isEnabled && field.stringValue == " \"a\"")
        }

        @Test func noNameInsertsNothing() async throws {
            let (_, editor) = try await open()
            await editor.insertColumn(beside: editor.session.current.columnIDs[0], isAfter: true)
            #expect(prompts.asked == ["column name"] && !editor.isDirty)
        }

        @Test func theFilterStaysWithItsColumn() async throws {
            let (_, editor) = try await open()
            editor.setFilter(.init(pattern: "[xz]", column: 1))
            await editor.filterSettled()
            #expect(editor.shownCount == 2)
            let column = editor.session.current.columnIDs[1]
            editor.moveColumn(column, by: -1)
            await editor.filterSettled()
            #expect(editor.filter.column == 0 && editor.shownCount == 2)
            editor.undo()
            await editor.filterSettled()
            #expect(editor.filter.column == 1 && editor.shownCount == 2)
            editor.deleteColumn(column)
            await editor.filterSettled()
            #expect(editor.filter == .init() && editor.shownCount == 3 && editor.message?.contains("filter") == true)
        }

        @Test func sqlSeesTheColumnsAsTheyAre() async throws {
            let (_, editor) = try await open()
            editor.deleteColumn(editor.session.current.columnIDs[0])
            prompts.chosenName = "n"
            await editor.insertColumn(beside: editor.session.current.columnIDs[0], isAfter: false)
            #expect(editor.sql.names.tables.first?.columns == ["n", "b"])
            editor.sql.text = "UPDATE data SET n = 'new' WHERE b = 'z'"
            editor.sql.run()
            await editor.sql.settled()
            #expect(editor.sql.preview?.proposal.list.count == 1)
            editor.sql.apply()
            #expect(editor.session.current.text(editor.row(2), column: 0) == "new")
            editor.sql.text = "SELECT b FROM data WHERE n = 'new'"
            var copied = ""
            editor.sql.copyText = { copied = $0 }
            editor.sql.copyAsDevDrawQuery()
            await editor.sql.settled()
            #expect(!copied.isEmpty, "\(editor.sql.problem ?? "")")
        }

        @Test func columnsSurviveACrash() async throws {
            var editor: FileEditor? = try await open().editor
            prompts.chosenName = "n"
            if let editor { await editor.insertColumn(beside: editor.session.current.columnIDs[1], isAfter: true) }
            await editor?.keepingSettled()
            editor = nil
            let model = ViewerModel(surroundings: surroundings, prompts: prompts)
            model.continueUnsavedChanges(of: file)
            try await settle(model)
            #expect(model.editor?.session.current.columns == ["a", "b", "n"] && model.editor?.isDirty == true)
        }
    }
#endif
