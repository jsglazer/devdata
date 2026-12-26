#if os(macOS)
    import AppKit
    import DevDataCore
    import DevStyleKit
    import SwiftUI

    /// The table on the Mac. `NSTableView` asks only for the rows on screen.
    struct GridView: NSViewRepresentable {
        let editor: FileEditor
        /// Read here, so that SwiftUI updates the grid after each change.
        let revision: Int
        let theme: DSTheme
        let jump: GridJump?

        func makeCoordinator() -> GridController { GridController() }

        func makeNSView(context: Context) -> NSScrollView { context.coordinator.scrollView }

        func updateNSView(_: NSScrollView, context: Context) { context.coordinator.show(editor, theme: theme, jump: jump) }
    }

    @MainActor
    final class GridController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        private static let numbers = NSUserInterfaceItemIdentifier("row numbers")

        let scrollView = NSScrollView()
        let table = CellTable()
        private(set) var typing: CellTyping?
        private(set) var editor: FileEditor?
        private var theme: DSTheme?
        private var revision = 0
        private var shownVersion = 0
        private var lastJumps: [GridJump] = []
        /// The column that Return edits: the one clicked or edited last.
        var column = 0
        /// The selected cells, or nil if whole rows are selected. Only `select` sets it to cells.
        var cells: CellRange?
        /// Whether the selected rows change because of the selected cells.
        private var isKeepingCells = false
        /// Tests use one of their own.
        var pasteboard = NSPasteboard.general
        /// The columns as they are on screen, after the one with the row numbers.
        private var columns: [ColumnID] = []
        /// Where each of them is, by the name that `NSTableView` knows it by.
        private var places: [NSUserInterfaceItemIdentifier: Int] = [:]

        override init() {
            super.init()
            table.dataSource = self
            table.delegate = self
            table.usesAlternatingRowBackgroundColors = false
            table.columnAutoresizingStyle = .noColumnAutoresizing
            table.gridStyleMask = [.solidVerticalGridLineMask, .solidHorizontalGridLineMask]
            table.style = .plain
            table.intercellSpacing = NSSize(width: 1, height: 1)
            table.allowsMultipleSelection = true
            // Dragging does not move a column. The context menu does, because that changes the file.
            table.allowsColumnReordering = false
            table.setAccessibilityLabel("Table")
            table.target = self
            table.action = #selector(clicked)
            table.doubleAction = #selector(doubleClicked)
            table.onReturn = { [weak self] in self?.editSelectedRow() }
            table.onDelete = { [weak self] in self?.deleteSelection() }
            table.grid = self
            let menu = NSMenu()
            menu.delegate = self
            menu.autoenablesItems = false
            table.menu = menu
            scrollView.documentView = table
            scrollView.hasVerticalScroller = true
            scrollView.hasHorizontalScroller = true
        }

        func show(_ editor: FileEditor, theme: DSTheme, jump: GridJump?) {
            let isNewFile = self.editor !== editor
            if isNewFile || self.theme != theme || revision != editor.revision {
                let oldColumns = columns, oldCount = isNewFile ? 0 : table.numberOfRows, selected = table.selectedRowIndexes
                if isNewFile {
                    typing?.close()
                    cells = nil
                    showColumns(of: editor.session.current, isNewFile: true)
                    editor.finishTyping = { [weak self] in self?.typing?.finish() ?? true }
                    editor.selectedRows = { [weak self, weak editor] in
                        guard let self, let editor else { return [] }
                        return table.selectedRowIndexes.filter { $0 < editor.shownCount }.map(editor.row)
                    }
                    editor.fillCells = { [weak self] in self?.fill(isDown: $0) ?? false }
                    editor.focusTable = { [weak self] in if let table = self?.table { table.window?.makeFirstResponder(table) } }
                    column = 0
                } else { showColumns(of: editor.session.current, isNewFile: false) }
                self.editor = editor
                self.theme = theme
                revision = editor.revision
                table.backgroundColor = theme.platformColor("bg")
                table.styleHeader(theme)
                (table.headerView as? TableHeader)?.menuOfColumn = { [weak self] in self?.headerMenu(at: $0) }
                table.gridColor = theme.platformColor("border")
                table.rowHeight = GridMetrics.rowHeight(fontSize: theme.size("ui-size"))
                let isSame = !isNewFile && columns == oldColumns && table.numberOfRows == oldCount && shownVersion == editor.shownVersion
                shownVersion = editor.shownVersion
                keepingCells {
                    table.reloadData()
                    if isSame { table.selectRowIndexes(selected, byExtendingSelection: false) }
                }
                // Other cells may be there now. Then only one stays selected, so that nobody changes cells without having seen them.
                if !isSame, let cells { selectOneCell(inRow: cells.start.row) }
                if isNewFile { table.deselectAll(nil); table.scrollToTop() }
            }
            // One comes from the toolbar and one from the last change.
            let jumps = [jump, editor.jump].compactMap(\.self)
            // Coming back from the tree is no reason to repeat an old one.
            if isNewFile { lastJumps = jumps }
            for new in jumps where !lastJumps.contains(new) && new.row < table.numberOfRows {
                table.scrollRowToVisible(new.row)
                guard new.selects else { continue }
                if let cells {
                    if !cells.rows.contains(new.row) { selectOneCell(inRow: new.row) }
                } else { table.selectRowIndexes([new.row], byExtendingSelection: false) }
            }
            lastJumps = jumps
        }

        private func selectOneCell(inRow row: Int) {
            guard table.numberOfRows > 0 else { cells = nil; return }
            select(CellRange(row: max(0, min(row, table.numberOfRows - 1)), column: column), scrolls: false)
        }

        /// Runs something that changes the selected rows of the table while cells stay selected.
        func keepingCells(_ body: () -> Void) {
            isKeepingCells = true
            body()
            isKeepingCells = false
        }

        func tableViewSelectionDidChange(_: Notification) { if !isKeepingCells { selectWholeRows() } }
        func tableViewColumnDidResize(_: Notification) { if cells != nil { drawSelection() } }

        /// Brings the columns up to date. Those that stay keep their width, and one that appears comes into view.
        private func showColumns(of file: EditedFile, isNewFile: Bool) {
            let new = file.columnIDs, old = columns
            guard isNewFile || new != old else { return }
            let kept = isNewFile ? [] : Set(new)
            if isNewFile {
                for column in table.tableColumns { table.removeTableColumn(column) }
                let numbers = NSTableColumn(identifier: Self.numbers)
                numbers.title = "#"
                numbers.width = GridMetrics.numberWidth
                table.addTableColumn(numbers)
            } else {
                for gone in old where !kept.contains(gone) { table.tableColumn(withIdentifier: Self.name(gone)).map(table.removeTableColumn) }
            }
            let there = isNewFile ? [] : Set(old), titles = file.columns
            for (place, id) in new.enumerated() {
                if !there.contains(id) {
                    let column = NSTableColumn(identifier: Self.name(id))
                    column.title = titles[place]
                    column.width = GridMetrics.columnWidth
                    table.addTableColumn(column)
                }
                // Looking for the place of a column takes time, and in a new file each one is at the end already.
                if !isNewFile, table.tableColumns[place + 1].identifier != Self.name(id) {
                    table.moveColumn(table.column(withIdentifier: Self.name(id)), toColumn: place + 1)
                }
            }
            columns = new
            places = Dictionary(uniqueKeysWithValues: new.enumerated().map { (Self.name($1), $0) })
            guard !isNewFile else { return }
            let appeared = new.firstIndex { !there.contains($0) }
            // Return goes on editing the same column.
            let same = old.indices.contains(column) ? new.firstIndex(of: old[column]) : nil
            column = appeared ?? same ?? min(column, new.count - 1)
            if appeared != nil || old.count == new.count { table.scrollColumnToVisible(column + 1) }
        }

        private static func name(_ column: ColumnID) -> NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier(String(column.number)) }

        // MARK: Cells

        func numberOfRows(in _: NSTableView) -> Int { editor?.shownCount ?? 0 }

        func tableView(_ table: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let editor, let theme, let tableColumn else { return nil }
            let id = NSUserInterfaceItemIdentifier("cell")
            let cell = table.makeView(withIdentifier: id, owner: nil) as? GridCell ?? GridCell(identifier: id)
            if let column = places[tableColumn.identifier] {
                cell.show(
                    editor.session.current.preview(editor.row(row), column: column) ?? "",
                    color: theme.platformColor("fg"),
                    font: theme.platformFont("ui-font", sizeToken: "ui-size"),
                )
            } else {
                cell.show(String(editor.number(row)), color: theme.platformColor("muted"), font: theme.platformFont("mono-font", sizeToken: "ui-size"))
            }
            return cell
        }

        func tableView(_: NSTableView, rowViewForRow _: Int) -> NSTableRowView? {
            let view = GridRowView()
            view.color = theme?.platformColor("selection")
            view.area = { [weak self] in self?.selectedArea }
            return view
        }

        // MARK: Editing

        @objc private func clicked() { if table.clickedColumn > 0 { column = table.clickedColumn - 1 } }

        @objc private func doubleClicked() {
            guard table.clickedRow >= 0, table.clickedColumn > 0 else { return }
            edit(row: table.clickedRow, column: table.clickedColumn - 1)
        }

        private func editSelectedRow() { if table.selectedRow >= 0 { edit(row: cells?.start.row ?? table.selectedRow, column: column) } }
        func deleteSelectedRows() { if !table.selectedRowIndexes.isEmpty { editor?.deleteRows(table.selectedRowIndexes) } }

        /// Opens a cell for typing, after the one that is open now.
        func edit(row: Int, column: Int) {
            guard typing?.finish() ?? true, let editor, let theme, editor.canEdit(row, column: column) else { return }
            select(CellRange(row: row, column: column))
            let id = editor.row(row)
            let text = editor.session.current.text(id, column: column) ?? ""
            typing = CellTyping(text, over: table.frameOfCell(atColumn: column + 1, row: row), in: table, theme: theme) { [weak editor] new in
                editor?.set(id, column: column, to: new) ?? true
            } onClose: { [weak self] move in
                self?.typing = nil
                self?.edit(after: move, row: row, column: column)
            }
        }

        private func edit(after move: CellTyping.Move, row: Int, column: Int) {
            guard let editor, move != .stay else { return }
            let columns = editor.session.current.columnCount
            let cell = row * columns + column + (move == .next ? 1 : -1)
            guard cell >= 0, cell < editor.shownCount * columns else { return }
            edit(row: cell / columns, column: cell % columns)
        }

        // MARK: Context menu

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let editor, table.clickedRow >= 0 else { return }
            let clicked = table.clickedColumn - 1, isInRows = table.selectedRowIndexes.contains(table.clickedRow)
            if clicked < 0 {
                if !isInRows { table.selectRowIndexes([table.clickedRow], byExtendingSelection: false) } else { selectWholeRows() }
            } else if !isInRows || cells?.columns.contains(clicked) == false {
                select(CellRange(row: table.clickedRow, column: clicked), scrolls: false)
            }
            let count = table.selectedRowIndexes.count, canAddRows = editor.session.current.canAddRows && !editor.isSaving
            add("Edit Value", #selector(doubleClicked), isEnabled: table.clickedColumn > 0 && !editor.isSaving, to: menu)
            if clickedNode != nil { add("Show in Tree", #selector(showInTree), isEnabled: true, to: menu) }
            menu.addItem(.separator())
            addCellItems(to: menu)
            menu.addItem(.separator())
            add("Add Row Below", #selector(addRowBelow), isEnabled: canAddRows, to: menu)
            add(count == 1 ? "Delete Row" : "Delete \(count.formatted()) Rows", #selector(deleteFromMenu), isEnabled: !editor.isSaving, to: menu)
            if editor.session.current.canChangeColumns, columns.indices.contains(table.clickedColumn - 1) {
                menu.addItem(.separator())
                addColumnItems(table.clickedColumn - 1, to: menu)
            }
        }

        /// - Parameter place: the column in the table, where 0 has the row numbers.
        func headerMenu(at place: Int) -> NSMenu? {
            guard let editor, editor.session.current.canChangeColumns, columns.indices.contains(place - 1) else { return nil }
            let menu = NSMenu()
            menu.autoenablesItems = false
            addColumnItems(place - 1, to: menu)
            return menu
        }

        private func addColumnItems(_ place: Int, to menu: NSMenu) {
            guard let editor else { return }
            let first = menu.items.count, isEnabled = !editor.isSaving
            let name = String(editor.session.current.columns[place].prefix(40))
            add("Insert Column Left…", #selector(insertColumnLeft), isEnabled: isEnabled, to: menu)
            add("Insert Column Right…", #selector(insertColumnRight), isEnabled: isEnabled, to: menu)
            add("Move Column Left", #selector(moveColumnLeft), isEnabled: isEnabled && place > 0, to: menu)
            add("Move Column Right", #selector(moveColumnRight), isEnabled: isEnabled && place < columns.count - 1, to: menu)
            add("Delete Column “\(name)”", #selector(deleteColumn), isEnabled: isEnabled && columns.count > 1, to: menu)
            for item in menu.items[first...] { item.representedObject = columns[place] }
        }

        @objc private func insertColumnLeft(_ item: NSMenuItem) { insertColumn(item, isAfter: false) }
        @objc private func insertColumnRight(_ item: NSMenuItem) { insertColumn(item, isAfter: true) }
        @objc private func moveColumnLeft(_ item: NSMenuItem) { if let id = item.representedObject as? ColumnID { editor?.moveColumn(id, by: -1) } }
        @objc private func moveColumnRight(_ item: NSMenuItem) { if let id = item.representedObject as? ColumnID { editor?.moveColumn(id, by: 1) } }
        @objc private func deleteColumn(_ item: NSMenuItem) { if let id = item.representedObject as? ColumnID { editor?.deleteColumn(id) } }

        private func insertColumn(_ item: NSMenuItem, isAfter: Bool) {
            guard let editor, let id = item.representedObject as? ColumnID else { return }
            Task { await editor.insertColumn(beside: id, isAfter: isAfter) }
        }

        func add(_ title: String, _ action: Selector, isEnabled: Bool, to menu: NSMenu) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = isEnabled
            menu.addItem(item)
        }

        /// The cell in the tree, or its row if there is no such name.
        private var clickedNode: TreeNode? {
            guard let editor, table.clickedRow >= 0, table.clickedRow < editor.shownCount else { return nil }
            let file = editor.session.current, row = editor.row(table.clickedRow)
            return (table.clickedColumn > 0 ? file.node(row, column: table.clickedColumn - 1) : nil) ?? file.node(of: row)
        }

        @objc private func showInTree() { if let clickedNode { editor?.show(tree: true, at: clickedNode) } }
        @objc private func addRowBelow() { editor?.addRow(below: table.clickedRow) }
        @objc private func deleteFromMenu() { deleteSelectedRows() }
    }

    extension NSTableView {
        /// The first row right below the header, which lies over the top of the rows.
        func scrollToTop() { scroll(NSPoint(x: 0, y: -(headerView?.frame.height ?? 0))) }
    }

    /// A table that edits with Return and deletes with the delete key.
    class GridTable: NSTableView {
        var onReturn: () -> Void = {}
        var onDelete: () -> Void = {}
        /// The left and right arrow keys, for the tree.
        var onSide: ((_ isRight: Bool) -> Void)?

        override func keyDown(with event: NSEvent) {
            switch event.charactersIgnoringModifiers?.unicodeScalars.first?.value {
            case 0x0D, 0x03: onReturn()
            case 0x7F, 0xF728: onDelete()
            case 0xF702 where onSide != nil: onSide?(false)
            case 0xF703 where onSide != nil: onSide?(true)
            default: super.keyDown(with: event)
            }
        }
    }

    final class GridRowView: NSTableRowView {
        var color: NSColor?
        /// The part of the table that is selected, if it is not the whole row.
        var area: () -> NSRect? = { nil }
        /// Keeps the text colours of the style readable on a selected row.
        override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

        override func drawSelection(in _: NSRect) {
            (color ?? .selectedContentBackgroundColor).setFill()
            guard let area = area() else { bounds.fill(); return }
            let part = convert(area, from: superview)
            NSRect(x: part.minX, y: bounds.minY, width: part.width, height: bounds.height).fill()
        }
    }

    final class GridCell: NSTableCellView {
        private let label = NSTextField(labelWithString: "")

        init(identifier: NSUserInterfaceItemIdentifier) {
            super.init(frame: .zero)
            self.identifier = identifier
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            textField = label
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: GridMetrics.padding),
                label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -GridMetrics.padding),
                label.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        }

        @available(*, unavailable) required init?(coder _: NSCoder) { nil }

        func show(_ text: String, color: NSColor, font: NSFont) {
            label.stringValue = text
            label.textColor = color
            label.font = font
        }
    }
#endif
