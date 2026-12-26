#if os(macOS)
    @testable import DevData
    import DevDataCore
    import DevStyleKit
    import SwiftUI
    import Testing

    /// Selecting, copying, pasting, emptying and filling cells in the real grid, with a clipboard of their own.
    extension EditorTests {
        @MainActor
        private struct Grid {
            let editor: FileEditor
            let controller = GridController()
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
            var table: CellTable { controller.table }

            init(_ editor: FileEditor) {
                self.editor = editor
                window.isReleasedWhenClosed = false
                window.contentView = controller.scrollView
                controller.pasteboard = .withUniqueName()
                show()
                window.contentView?.layoutSubtreeIfNeeded()
                window.makeFirstResponder(table)
            }

            func show() { controller.show(editor, theme: DSTheme.builtinDefault(.light), jump: nil) }

            func close() { controller.pasteboard.releaseGlobally(); window.close() }

            private func event(_ type: NSEvent.EventType, _ row: Int, _ column: Int, _ keys: NSEvent.ModifierFlags, clicks: Int) throws -> NSEvent {
                let cell = table.frameOfCell(atColumn: column + 1, row: row)
                return try #require(NSEvent.mouseEvent(
                    with: type, location: table.convert(NSPoint(x: cell.midX, y: cell.midY), to: nil), modifierFlags: keys, timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1,
                ))
            }

            func click(_ row: Int, _ column: Int, _ keys: NSEvent.ModifierFlags = [], clicks: Int = 1) throws {
                try table.mouseDown(with: event(.leftMouseDown, row, column, keys, clicks: clicks))
                try table.mouseUp(with: event(.leftMouseUp, row, column, keys, clicks: clicks))
            }

            func drag(from start: (Int, Int), to end: (Int, Int)) throws {
                try table.mouseDown(with: event(.leftMouseDown, start.0, start.1, [], clicks: 1))
                try table.mouseDragged(with: event(.leftMouseDragged, end.0, end.1, [], clicks: 1))
                try table.mouseUp(with: event(.leftMouseUp, end.0, end.1, [], clicks: 1))
            }

            func press(_ key: Int, _ keys: NSEvent.ModifierFlags = []) throws {
                let text = try String(#require(Unicode.Scalar(key)))
                try table.keyDown(with: #require(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: keys, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                    characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: 0,
                )))
            }

            /// As the Edit menu does it.
            func perform(_ action: Selector) { #expect(table.tryToPerform(action, with: nil)); show() }

            var texts: [[String?]] {
                (0 ..< editor.shownCount).map { row in
                    (0 ..< editor.session.current.columnCount).map { editor.session.current.text(editor.row(row), column: $0) }
                }
            }
        }

        private func grid(_ text: String = "a,b,c\n1,2,3\n4,5,6\n7,8,9\n") throws -> Grid {
            try Grid(FileEditor(testing: DataFile(bytes: Array(text.utf8), options: .init(kind: text.hasPrefix("[") ? .json : .csv))))
        }

        @Test func theMouseSelectsCells() throws {
            let grid = try grid()
            defer { grid.close() }
            try grid.click(1, 1)
            #expect(grid.controller.cells == CellRange(row: 1, column: 1) && grid.table.selectedRowIndexes == [1])
            try grid.click(2, 2, .shift)
            #expect(grid.controller.cells?.rows == 1 ..< 3 && grid.controller.cells?.columns == 1 ..< 3)
            #expect(grid.editor.selectedRows().count == 2)
            try grid.drag(from: (2, 1), to: (0, 0))
            #expect(grid.controller.cells?.rows == 0 ..< 3 && grid.controller.cells?.columns == 0 ..< 2)
            // Only the selected cells have the colour.
            let row = try #require(grid.table.rowView(atRow: 1, makeIfNecessary: true) as? GridRowView)
            #expect(row.isSelected && row.area()?.minX == grid.table.rect(ofColumn: 1).minX && row.area()?.maxX == grid.table.rect(ofColumn: 2).maxX)
            try grid.click(1, 2, clicks: 2)
            #expect(grid.controller.typing?.textView.string == "6" && grid.controller.cells == CellRange(row: 1, column: 2))
            grid.controller.typing?.textView.string = "typed"
            try grid.click(0, 0)
            #expect(grid.controller.typing == nil && grid.texts[1][2] == "typed")
            // Any other change of the selected rows, such as by VoiceOver, means whole rows.
            grid.table.selectRowIndexes([0, 2], byExtendingSelection: false)
            #expect(grid.controller.cells == nil && grid.controller.selection?.isWholeRows == true && row.area() == nil)
        }

        /// The commands of the menu bar find the table by themselves, and no two of them have the same keys.
        @Test func theEditMenuReachesTheCells() throws {
            let grid = try grid()
            defer { grid.close() }
            try grid.drag(from: (0, 1), to: (1, 2))
            // For looking at: four selected cells.
            let view = grid.controller.scrollView
            let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: image)
            try Attachment.record(Array(#require(image.representation(using: .png, properties: [:]))), named: "selected-cells.png")

            func items(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) } }
            let all = try items(#require(NSApp.mainMenu))
            for action in [#selector(CellTable.copy(_:)), #selector(CellTable.cut(_:)), #selector(CellTable.paste(_:)), #selector(CellTable.delete(_:))] {
                let item = try #require(all.first { $0.action == action }, "\(action)")
                grid.controller.pasteboard.setString("x", forType: .string)
                #expect(grid.table.validateUserInterfaceItem(item))
            }
            for title in ["Fill Down", "Fill Right"] {
                let item = try #require(all.first { $0.title == title })
                let same = all.filter { $0.keyEquivalent == item.keyEquivalent && $0.keyEquivalentModifierMask == item.keyEquivalentModifierMask }
                #expect(!item.keyEquivalent.isEmpty && same.count == 1)
            }
        }

        @Test func theArrowKeysSelectCells() throws {
            let grid = try grid()
            defer { grid.close() }
            grid.table.selectRowIndexes([1], byExtendingSelection: false)
            try grid.press(0xF703)
            #expect(grid.controller.cells == CellRange(row: 1, column: 0))
            try grid.press(0xF703)
            try grid.press(0xF700)
            #expect(grid.controller.cells == CellRange(row: 0, column: 1))
            try grid.press(0xF700)
            #expect(grid.controller.cells == CellRange(row: 0, column: 1), "It stops at the edge")
            try grid.press(0xF701, .shift)
            try grid.press(0xF703, [.shift, .command])
            #expect(grid.controller.cells == CellRange(.init(row: 0, column: 1), .init(row: 1, column: 2)))
            grid.table.selectAll(nil)
            #expect(grid.controller.cells?.rows == 0 ..< 3 && grid.controller.cells?.columns == 0 ..< 3)
        }

        @Test func deleteEmptiesCellsAndDeletesOnlyWholeRows() throws {
            let grid = try grid()
            defer { grid.close() }
            try grid.drag(from: (0, 1), to: (1, 1))
            try grid.press(0x7F)
            grid.show()
            #expect(grid.texts == [["1", "", "3"], ["4", "", "6"], ["7", "8", "9"]])
            grid.editor.undo()
            grid.show()
            #expect(!grid.editor.isDirty && grid.controller.cells?.rows == 0 ..< 2, "The cells stay selected, not whole rows")
            try grid.press(0x7F)
            #expect(grid.editor.shownCount == 3)
            grid.editor.undo()
            grid.show()
            grid.controller.selectWholeRows()
            try grid.press(0x7F)
            #expect(grid.texts == [["7", "8", "9"]])
        }

        @Test func cellsAreCopiedAndPasted() throws {
            let grid = try grid("a,b,c\n1,\"x\ty\",3\n4,,6\n7,8,9\n")
            defer { grid.close() }
            try grid.drag(from: (0, 0), to: (1, 1))
            grid.perform(#selector(CellTable.copy(_:)))
            #expect(grid.controller.pasteboard.string(forType: .string) == "1\t\"x\ty\"\n4\t")
            try grid.click(1, 1)
            grid.perform(#selector(CellTable.paste(_:)))
            #expect(grid.texts == [["1", "x\ty", "3"], ["4", "1", "x\ty"], ["7", "4", ""]])
            #expect(grid.controller.cells?.rows == 1 ..< 3 && grid.controller.cells?.columns == 1 ..< 3, "What was pasted is selected")
            grid.editor.undo()
            #expect(!grid.editor.isDirty, "One step")
            grid.show()
            try grid.click(2, 2)
            grid.perform(#selector(CellTable.paste(_:)))
            #expect(!grid.editor.isDirty && grid.editor.message?.contains("2 rows and 2 columns") == true)
        }

        @Test func aPasteFillsTheSelection() throws {
            let grid = try grid()
            defer { grid.close() }
            func paste(_ text: String) { grid.controller.pasteboard.clearContents(); grid.controller.pasteboard.setString(text, forType: .string)
                grid.perform(#selector(CellTable.paste(_:)))
            }
            try grid.drag(from: (0, 1), to: (2, 2))
            paste("x")
            #expect(grid.texts == [["1", "x", "x"], ["4", "x", "x"], ["7", "x", "x"]])
            paste("r\ts\r\n")
            #expect(grid.texts == [["1", "r", "s"], ["4", "r", "s"], ["7", "r", "s"]])
            // Two rows do not fit evenly into three.
            paste("y\nz")
            #expect(grid.texts == [["1", "y", "s"], ["4", "z", "s"], ["7", "r", "s"]])
            grid.table.selectRowIndexes([2], byExtendingSelection: false)
            paste("one")
            #expect(grid.texts[2] == ["one", "r", "s"], "One value does not fill a whole row")
            paste("1\t2\t3")
            #expect(grid.texts[2] == ["1", "2", "3"])
        }

        @Test func cutEmptiesTheCells() throws {
            let grid = try grid()
            defer { grid.close() }
            try grid.drag(from: (0, 0), to: (0, 1))
            grid.perform(#selector(CellTable.cut(_:)))
            #expect(grid.texts[0] == ["", "", "3"] && grid.controller.pasteboard.string(forType: .string) == "1\t2")
        }

        @Test func cellsAreFilledDownAndRight() throws {
            let grid = try grid()
            defer { grid.close() }
            #expect(!grid.editor.fillCells(true), "Nothing is selected")
            try grid.drag(from: (0, 0), to: (2, 1))
            #expect(grid.editor.fillCells(true))
            #expect(grid.texts == [["1", "2", "3"], ["1", "2", "6"], ["1", "2", "9"]])
            #expect(grid.editor.fillCells(false))
            #expect(grid.texts == [["1", "1", "3"], ["1", "1", "6"], ["1", "1", "9"]])
            // A single cell gets what is above it or to its left.
            try grid.click(1, 2)
            #expect(grid.editor.fillCells(true) && grid.texts[1][2] == "3")
            #expect(grid.editor.fillCells(false) && grid.texts[1][2] == "1")
            try grid.click(0, 0)
            #expect(!grid.editor.fillCells(true) && !grid.editor.fillCells(false))
        }

        @Test func aRefusedPasteSaysWhere() throws {
            let grid = try grid(#"[{"n": 1, "t": "x"}, {"n": 2, "t": null}]"#)
            defer { grid.close() }
            grid.controller.pasteboard.setString("5\nx", forType: .string)
            try grid.click(0, 0)
            grid.perform(#selector(CellTable.paste(_:)))
            #expect(!grid.editor.isDirty && grid.editor.message?.contains("Row 2, “n”: “x” is not a number") == true)
            // A null stays one inside DevData.
            try grid.click(1, 1)
            grid.perform(#selector(CellTable.copy(_:)))
            try grid.click(0, 1)
            grid.perform(#selector(CellTable.paste(_:)))
            #expect(grid.texts == [["1", "null"], ["2", "null"]])
            #expect(try String(validating: grid.editor.session.current.newBytes(memory: .unlimited), as: UTF8.self) ==
                #"[{"n": 1, "t": null}, {"n": 2, "t": null}]"#)
        }

        /// The selection must never move on to cells that nobody selected.
        @Test func otherRowsLeaveOneCellSelected() async throws {
            let grid = try grid()
            defer { grid.close() }
            try grid.drag(from: (0, 0), to: (1, 2))
            grid.editor.setFilter(.init(pattern: "[47]"))
            await grid.editor.filterSettled()
            grid.show()
            #expect(grid.editor.shownCount == 2 && grid.controller.cells?.rows.count == 1 && grid.controller.cells?.columns.count == 1)
            // Filtered rows are the ones that are filled.
            try grid.drag(from: (0, 1), to: (1, 1))
            #expect(grid.editor.fillCells(true))
            grid.editor.setFilter(.init())
            #expect(grid.texts == [["1", "2", "3"], ["4", "5", "6"], ["7", "5", "9"]])
            await grid.editor.filterSettled()
            grid.show()
            grid.editor.addRow(below: 0)
            grid.show()
            #expect(grid.controller.cells?.rows == 1 ..< 2, "The new row's cell is selected")
        }
    }
#endif
