#if os(macOS)
    import AppKit
    @testable import DevData
    import DevDataCore
    import DevStyleKit
    import Testing

    /// The real tree in a window.
    @MainActor
    struct TreeViewTests {
        private static let text = #"{"title": "T", "rows": [{"a": 1, "in": {"x": null}}, {"a": 2, "in": {"x": "y"}}], "n": 0.50}"#
        private let editor: FileEditor
        private let controller = TreeController()
        private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 400), styleMask: [.titled], backing: .buffered, defer: false)

        init() throws { try self.init(Self.text) }

        private init(_ text: String) throws {
            editor = try FileEditor(testing: DataFile(bytes: Array(text.utf8), options: .init(kind: .jsonc)))
            window.isReleasedWhenClosed = false
            window.contentView = controller.scrollView
            editor.show(tree: true)
            update()
        }

        /// What SwiftUI does after each change.
        private func update() { controller.show(editor, theme: .builtinDefault(.light), jump: editor.treeJump) }

        private func names() -> [String] { controller.tree.map { tree in (0 ..< tree.lineCount).map { tree[$0].name } } ?? [] }

        private func press(_ key: String) throws {
            try window.firstResponder?.keyDown(with: #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0,
            )))
        }

        @Test func theKeyboardOpensEditsAndDeletes() throws {
            let right = "\u{F703}", left = "\u{F702}"
            window.makeFirstResponder(controller.table)
            #expect(names() == ["", "title", "rows", "n"])
            controller.table.selectRowIndexes([2], byExtendingSelection: false)
            for _ in 0 ..< 3 { try press(right) }
            #expect(names() == ["", "title", "rows", "1", "a", "in", "2", "n"] && controller.table.selectedRow == 3)
            try press(right)
            #expect(controller.table.selectedRow == 4)
            try press("\r")
            let view = try #require(controller.typing?.textView)
            #expect(view.string == "1")
            view.string = "no number"
            view.doCommand(by: #selector(NSResponder.insertNewline))
            #expect(controller.typing != nil && editor.message != nil)
            view.string = "7"
            // Tab goes over the closed object and the closed row to the next simple value.
            view.doCommand(by: #selector(NSResponder.insertTab))
            #expect(editor.session.current.text(editor.row(0), column: 0) == "7" && controller.table.selectedRow == 7)
            controller.typing?.close()
            update()
            controller.table.selectRowIndexes([4], byExtendingSelection: false)
            try press(left)
            #expect(controller.table.selectedRow == 3)
            try press("\u{7F}")
            update()
            #expect(names() == ["", "title", "rows", "1", "n"] && editor.session.current.rowCount == 1)
            editor.undo()
            update()
            #expect(names() == ["", "title", "rows", "1", "a", "in", "2", "n"] && controller.table.selectedRow == 3)
        }

        @Test func undoOpensTheWayToWhatChanged() {
            for line in [2, 3, 5] { controller.setOpen(line, true) }
            controller.edit(6)
            controller.typing?.textView.string = "12"
            #expect(controller.typing?.finish() == true)
            update()
            controller.setOpen(0, false)
            #expect(names() == [""])
            editor.undo()
            update()
            #expect(names() == ["", "title", "rows", "1", "a", "in", "x", "2", "n"] && controller.table.selectedRow == 6)
            #expect(!editor.session.isDirty)
        }

        @Test func aNewRowIsShownBelowTheSelectedOne() {
            for line in [2, 3] { controller.setOpen(line, true) }
            controller.table.selectRowIndexes([5], byExtendingSelection: false)
            editor.addRow(after: editor.selectedRows().last)
            update()
            #expect(names() == ["", "title", "rows", "1", "a", "in", "2", "3", "n"] && controller.table.selectedRow == 6)
            controller.setOpen(6, true)
            #expect(editor.session.current.rowCount == 3 && controller.tree.map { $0.text($0[7]).value } == "null")
        }

        @Test func aFileWithoutATableIsATreeOnly() throws {
            let test = try TreeViewTests(#"{"window": {"w": 100}, /* why */ "tags": ["a", null]}"#)
            #expect(test.editor.showsTree && !test.editor.session.current.canAddRows)
            test.editor.show(tree: false)
            #expect(test.editor.showsTree)
            test.controller.setOpen(1, true)
            test.controller.edit(2)
            test.controller.typing?.textView.string = "250"
            #expect(test.controller.typing?.finish() == true && test.editor.session.isDirty)
        }

        @Test func everyLineCanBeDrawn() throws {
            for line in [2, 3, 5] { controller.setOpen(line, true) }
            controller.table.layoutSubtreeIfNeeded()
            let cells = (0 ..< controller.table.numberOfRows).map { row in
                (0 ..< 3).map { (controller.table.view(atColumn: $0, row: row, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue ?? "-" }
            }
            #expect(cells[1 ... 6].map(\.self) == [
                ["title", "T", "text"], ["rows", "2 items", "list"], ["1", "a: 1", "object"], ["a", "1", "number"], ["in", "1 name", "object"], [
                    "x",
                    "null",
                    "null",
                ],
            ])
            let cell = try #require(controller.table.view(atColumn: 0, row: 3, makeIfNecessary: true) as? TreeNameCell)
            cell.triangle.performClick(nil)
            #expect(names() == ["", "title", "rows", "1", "2", "n"])
        }
    }

    /// The way from the disk to the tree and back.
    extension EditorTests {
        @Test func aSettingsFileIsEditedInTheTreeAndSaved() async throws {
            let url = folder.appending(path: "settings.jsonc")
            try Data("{\n  // size\n  \"w\": 100, // px\n  \"x\": null,\n}\n".utf8).write(to: url)
            let model = ViewerModel(surroundings: surroundings, prompts: prompts)
            model.open(url)
            try await settle(model)
            let editor = try #require(model.editor)
            let tree = JSONTree(editor.session.current)
            #expect(editor.set(tree[1].node, to: "120") && editor.set(tree[2].node, to: "true"))
            #expect(await editor.save())
            #expect(try String(contentsOf: url, encoding: .utf8) == "{\n  // size\n  \"w\": 120, // px\n  \"x\": true,\n}\n")
        }

        @Test func refreshKeepsTheTreeAndShowInTreeOpensACell() async throws {
            let url = folder.appending(path: "data.json")
            try Data(#"[{"a": {"b": 1}}]"#.utf8).write(to: url)
            let model = ViewerModel(surroundings: surroundings, prompts: prompts)
            model.open(url)
            try await settle(model)
            let editor = try #require(model.editor)
            #expect(!editor.showsTree)
            let node = try #require(editor.session.current.node(editor.row(0), column: 0))
            editor.show(tree: true, at: node)
            let controller = TreeController()
            controller.show(editor, theme: .builtinDefault(.light), jump: editor.treeJump)
            #expect(controller.table.selectedRow == 2 && controller.tree?[2].name == "a")
            try Data(#"[{"a": 5}, {"a": 6}]"#.utf8).write(to: url)
            await model.refresh(editor)
            try await settle(model)
            #expect(model.editor?.showsTree == true && model.editor?.session.current.rowCount == 2)
        }
    }
#endif
