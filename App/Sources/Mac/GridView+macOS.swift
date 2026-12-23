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
        let table = GridTable()
        private(set) var typing: CellTyping?
        private var editor: FileEditor?
        private var theme: DSTheme?
        private var revision = 0
        private var lastJumps: [GridJump] = []
        /// The column that Return edits: the one clicked or edited last.
        private var column = 0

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
            // The columns stay in the order of the file.
            table.allowsColumnReordering = false
            table.setAccessibilityLabel("Table")
            table.target = self
            table.action = #selector(clicked)
            table.doubleAction = #selector(doubleClicked)
            table.onReturn = { [weak self] in self?.editSelectedRow() }
            table.onDelete = { [weak self] in self?.deleteSelectedRows() }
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
                if isNewFile {
                    typing?.close()
                    makeColumns(editor.session.current.original.columns)
                    editor.finishTyping = { [weak self] in self?.typing?.finish() ?? true }
                    editor.selectedRows = { [weak self, weak editor] in
                        guard let self, let editor else { return [] }
                        return table.selectedRowIndexes.filter { $0 < editor.shownCount }.map(editor.row)
                    }
                    editor.focusTable = { [weak self] in if let table = self?.table { table.window?.makeFirstResponder(table) } }
                    column = 0
                }
                self.editor = editor
                self.theme = theme
                revision = editor.revision
                table.backgroundColor = theme.platformColor("bg")
                table.styleHeader(theme)
                table.gridColor = theme.platformColor("border")
                table.rowHeight = GridMetrics.rowHeight(fontSize: theme.size("ui-size"))
                table.reloadData()
                if isNewFile { table.deselectAll(nil); table.scrollToTop() }
            }
            // One comes from the toolbar and one from the last change.
            let jumps = [jump, editor.jump].compactMap(\.self)
            // Coming back from the tree is no reason to repeat an old one.
            if isNewFile { lastJumps = jumps }
            for new in jumps where !lastJumps.contains(new) && new.row < table.numberOfRows {
                table.scrollRowToVisible(new.row)
                if new.selects { table.selectRowIndexes([new.row], byExtendingSelection: false) }
            }
            lastJumps = jumps
        }

        private func makeColumns(_ titles: [String]) {
            for column in table.tableColumns { table.removeTableColumn(column) }
            let numbers = NSTableColumn(identifier: Self.numbers)
            numbers.title = "#"
            numbers.width = GridMetrics.numberWidth
            table.addTableColumn(numbers)
            for (index, title) in titles.enumerated() {
                let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(String(index)))
                column.title = title
                column.width = GridMetrics.columnWidth
                table.addTableColumn(column)
            }
        }

        // MARK: Cells

        func numberOfRows(in _: NSTableView) -> Int { editor?.shownCount ?? 0 }

        func tableView(_ table: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let editor, let theme, let tableColumn else { return nil }
            let id = NSUserInterfaceItemIdentifier("cell")
            let cell = table.makeView(withIdentifier: id, owner: nil) as? GridCell ?? GridCell(identifier: id)
            if let column = Int(tableColumn.identifier.rawValue) {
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
            return view
        }

        // MARK: Editing

        @objc private func clicked() { if table.clickedColumn > 0 { column = table.clickedColumn - 1 } }

        @objc private func doubleClicked() {
            guard table.clickedRow >= 0, table.clickedColumn > 0 else { return }
            edit(row: table.clickedRow, column: table.clickedColumn - 1)
        }

        private func editSelectedRow() { if table.selectedRow >= 0 { edit(row: table.selectedRow, column: column) } }
        private func deleteSelectedRows() { if !table.selectedRowIndexes.isEmpty { editor?.deleteRows(table.selectedRowIndexes) } }

        /// Opens a cell for typing, after the one that is open now.
        func edit(row: Int, column: Int) {
            guard typing?.finish() ?? true, let editor, let theme, editor.canEdit(row, column: column) else { return }
            self.column = column
            table.selectRowIndexes([row], byExtendingSelection: false)
            table.scrollRowToVisible(row)
            table.scrollColumnToVisible(column + 1)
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
            if !table.selectedRowIndexes.contains(table.clickedRow) { table.selectRowIndexes([table.clickedRow], byExtendingSelection: false) }
            let count = table.selectedRowIndexes.count, canAddRows = editor.session.current.canAddRows && !editor.isSaving
            add("Edit Value", #selector(doubleClicked), isEnabled: table.clickedColumn > 0 && !editor.isSaving, to: menu)
            if clickedNode != nil { add("Show in Tree", #selector(showInTree), isEnabled: true, to: menu) }
            menu.addItem(.separator())
            add("Add Row Below", #selector(addRowBelow), isEnabled: canAddRows, to: menu)
            add(count == 1 ? "Delete Row" : "Delete \(count.formatted()) Rows", #selector(deleteFromMenu), isEnabled: !editor.isSaving, to: menu)
        }

        private func add(_ title: String, _ action: Selector, isEnabled: Bool, to menu: NSMenu) {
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
    final class GridTable: NSTableView {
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
        /// Keeps the text colours of the style readable on a selected row.
        override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

        override func drawSelection(in _: NSRect) {
            (color ?? .selectedContentBackgroundColor).setFill()
            bounds.fill()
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
