#if os(macOS)
    import AppKit
    import DevDataCore

    /// Cells side by side, from the one where the selection began to the one where it ends now. Columns count from 0 without the row numbers.
    struct CellRange: Equatable {
        struct Cell: Equatable { var row: Int, column: Int }

        var start: Cell
        var end: Cell

        init(_ start: Cell, _ end: Cell) { self.start = start; self.end = end }
        init(row: Int, column: Int) { self.init(Cell(row: row, column: column), Cell(row: row, column: column)) }

        var rows: Range<Int> { min(start.row, end.row) ..< max(start.row, end.row) + 1 }
        var columns: Range<Int> { min(start.column, end.column) ..< max(start.column, end.column) + 1 }
    }

    /// Selecting cells, and what can be done with them. The rows of the selected cells are also the selected rows of the table.
    extension GridController {
        /// What DevData itself copied, beside the text for other programs.
        static let exactCells = NSPasteboard.PasteboardType("com.jsglazer.devdata.cells")

        var selection: CellSelection? {
            guard let editor, !table.selectedRowIndexes.isEmpty else { return nil }
            if let cells { return CellSelection(rows: IndexSet(integersIn: cells.rows), columns: cells.columns, isWholeRows: false) }
            return CellSelection(rows: table.selectedRowIndexes, columns: 0 ..< editor.session.current.columnCount, isWholeRows: true)
        }

        func select(_ new: CellRange, scrolls: Bool = true) {
            cells = new
            column = new.start.column
            keepingCells { table.selectRowIndexes(IndexSet(integersIn: new.rows), byExtendingSelection: false) }
            drawSelection()
            guard scrolls else { return }
            table.scrollRowToVisible(new.end.row)
            table.scrollColumnToVisible(new.end.column + 1)
        }

        /// The selected rows stay, and now all their cells belong to the selection.
        func selectWholeRows() {
            guard cells != nil else { return }
            cells = nil
            drawSelection()
        }

        func drawSelection() { table.enumerateAvailableRowViews { view, _ in view.needsDisplay = true } }

        /// Where the selected cells are in the table from left to right, or nil if whole rows are selected.
        var selectedArea: NSRect? {
            cells.map { table.rect(ofColumn: $0.columns.lowerBound + 1).union(table.rect(ofColumn: $0.columns.upperBound)) }
        }

        /// Moves the selected cell, or the end of the selection.
        /// Returns false if whole rows are selected, where the arrow keys do what they do in any table. Left and right lead from there to a cell.
        func move(down: Int, right: Int, extends: Bool, toEdge: Bool) -> Bool {
            guard table.numberOfRows > 0 else { return false }
            guard let cells else {
                guard right != 0, !extends, table.selectedRow >= 0 else { return false }
                select(CellRange(row: table.selectedRow, column: column))
                return true
            }
            func moved(_ old: Int, _ step: Int, _ count: Int) -> Int {
                step == 0 ? old : toEdge ? (step < 0 ? 0 : count - 1) : max(0, min(count - 1, old + step))
            }
            let end = CellRange.Cell(row: moved(cells.end.row, down, table.numberOfRows), column: moved(cells.end.column, right, table.numberOfColumns - 1))
            select(extends ? CellRange(cells.start, end) : CellRange(end, end))
            return true
        }

        func selectAllCells() {
            guard table.numberOfRows > 0 else { return }
            select(CellRange(.init(row: 0, column: 0), .init(row: table.numberOfRows - 1, column: table.numberOfColumns - 2)), scrolls: false)
        }

        // MARK: Commands

        /// Returns false if there is nothing to copy.
        @discardableResult
        func copyCells() -> Bool {
            guard let editor, let selection else { return false }
            let text = editor.copiedText(selection)
            pasteboard.clearContents()
            pasteboard.setString(text.plain, forType: .string)
            pasteboard.setString(text.exact, forType: Self.exactCells)
            return true
        }

        func clearCells() { if let editor, let selection { _ = editor.clear(selection) } }

        func pasteCells() {
            guard let editor, let selection, let copied else { NSSound.beep(); return }
            guard let new = editor.paste(copied, into: selection), !selection.isWholeRows else { return }
            select(CellRange(
                .init(row: new.rows.lowerBound, column: new.columns.lowerBound),
                .init(row: new.rows.upperBound - 1, column: new.columns.upperBound - 1),
            ))
        }

        var canPaste: Bool { pasteboard.availableType(from: [Self.exactCells, .string]) != nil }

        private var copied: [[String?]]? {
            if let text = pasteboard.string(forType: Self.exactCells) { return CellText.cells(in: text, isExact: true) }
            return pasteboard.string(forType: .string).map { CellText.cells(in: $0, isExact: false) }
        }

        /// Returns false if there is nothing to do, also while the keyboard is in another part of the window.
        func fill(isDown: Bool) -> Bool {
            guard let editor, let selection, typing != nil || table.window?.firstResponder === table else { return false }
            return editor.fill(selection, isDown: isDown)
        }

        /// Empties selected cells, and deletes rows only if whole rows are selected.
        func deleteSelection() { if cells != nil { clearCells() } else { deleteSelectedRows() } }

        func addCellItems(to menu: NSMenu) {
            let isEnabled = editor?.isSaving == false, isWhole = cells == nil
            add("Cut", #selector(cutFromMenu), isEnabled: isEnabled, to: menu)
            add("Copy", #selector(copyFromMenu), isEnabled: true, to: menu)
            add("Paste", #selector(pasteFromMenu), isEnabled: isEnabled && canPaste, to: menu)
            add("Clear Cells", #selector(clearFromMenu), isEnabled: isEnabled, to: menu)
            add(
                "Fill Down",
                #selector(fillDownFromMenu),
                isEnabled: isEnabled && (isWhole ? table.selectedRowIndexes.count > 1 : table.selectedRow > 0),
                to: menu,
            )
            add("Fill Right", #selector(fillRightFromMenu), isEnabled: isEnabled && !isWhole && cells?.columns != 0 ..< 1, to: menu)
        }

        @objc private func cutFromMenu() { if copyCells() { clearCells() } }
        @objc private func copyFromMenu() { copyCells() }
        @objc private func pasteFromMenu() { pasteCells() }
        @objc private func clearFromMenu() { clearCells() }
        @objc private func fillDownFromMenu() { if let editor, let selection { _ = editor.fill(selection, isDown: true) } }
        @objc private func fillRightFromMenu() { if let editor, let selection { _ = editor.fill(selection, isDown: false) } }
    }

    /// A table where the mouse and the arrow keys select cells. A click on a row number, or with the Command key, selects whole rows.
    final class CellTable: GridTable {
        weak var grid: GridController?
        /// The mouse where it was last, while it selects cells.
        private var drag: NSEvent?
        private var scrolling: Timer?

        override func mouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil), row = row(at: point), place = column(at: point)
            let keys = event.modifierFlags
            // This opens the context menu.
            if keys.contains(.control) { super.mouseDown(with: event); return }
            guard let grid, row >= 0, place > 0, !keys.contains(.command), !keys.contains(.shift) || grid.cells != nil || selectedRow < 0 else {
                grid?.selectWholeRows()
                super.mouseDown(with: event)
                return
            }
            // A value that is being typed is taken over first. If it is refused, it stays open.
            guard window?.makeFirstResponder(self) != false, row < numberOfRows else { return }
            if event.clickCount == 2 { grid.edit(row: row, column: place - 1); return }
            let new = CellRange(row: row, column: place - 1)
            grid.select(keys.contains(.shift) ? CellRange(grid.cells?.start ?? new.start, new.end) : new, scrolls: false)
            drag = event
        }

        override func mouseDragged(with event: NSEvent) {
            guard drag != nil else { super.mouseDragged(with: event); return }
            drag = event
            followMouse()
            guard scrolling == nil else { return }
            // Goes on scrolling while the mouse rests outside.
            let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let drag = self.drag, !self.visibleRect.contains(self.convert(drag.locationInWindow, from: nil)) else { return }
                    self.followMouse()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            scrolling = timer
        }

        override func mouseUp(with event: NSEvent) {
            guard drag != nil else { super.mouseUp(with: event); return }
            drag = nil
            scrolling?.invalidate()
            scrolling = nil
        }

        private func followMouse() {
            guard let drag, let grid, let start = grid.cells?.start, numberOfRows > 0, numberOfColumns > 1 else { return }
            autoscroll(with: drag)
            let point = convert(drag.locationInWindow, from: nil)
            let columns = rect(ofColumn: 1).union(rect(ofColumn: numberOfColumns - 1)), last = rect(ofRow: numberOfRows - 1)
            let inside = NSPoint(x: max(columns.minX, min(columns.maxX - 1, point.x)), y: max(0, min(last.maxY - 1, point.y)))
            let new = CellRange(start, .init(row: max(0, row(at: inside)), column: max(0, column(at: inside) - 1)))
            if new != grid.cells { grid.select(new, scrolls: false) }
        }

        override func keyDown(with event: NSEvent) {
            let keys = event.modifierFlags.intersection([.shift, .command, .option, .control])
            let step: (down: Int, right: Int)? = switch event.charactersIgnoringModifiers?.unicodeScalars.first?.value {
            case 0xF700: (-1, 0)
            case 0xF701: (1, 0)
            case 0xF702: (0, -1)
            case 0xF703: (0, 1)
            default: nil
            }
            if let step, keys.isSubset(of: [.shift, .command]),
               grid?.move(down: step.down, right: step.right, extends: keys.contains(.shift), toEdge: keys.contains(.command)) == true { return }
            super.keyDown(with: event)
        }

        // MARK: The Edit menu

        @objc func copy(_: Any?) { grid?.copyCells() }
        @objc func cut(_: Any?) { if grid?.copyCells() == true { grid?.clearCells() } }
        @objc func paste(_: Any?) { grid?.pasteCells() }
        @objc func delete(_: Any?) { grid?.deleteSelection() }
        override func selectAll(_ sender: Any?) { if let grid, grid.cells != nil { grid.selectAllCells() } else { super.selectAll(sender) } }

        override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
            switch item.action {
            case #selector(copy(_:)): grid?.selection != nil
            case #selector(cut(_:)), #selector(delete(_:)): grid?.selection != nil && grid?.editor?.isSaving == false
            case #selector(paste(_:)): grid?.selection != nil && grid?.editor?.isSaving == false && grid?.canPaste == true
            default: super.validateUserInterfaceItem(item)
            }
        }
    }
#endif
