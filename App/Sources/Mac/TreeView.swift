#if os(macOS)
    import AppKit
    import DevDataCore
    import DevStyleKit
    import SwiftUI

    /// A request to show and select a value of the tree.
    struct TreeJump: Equatable {
        let id = UUID()
        let node: TreeNode
    }

    /// The JSON tree on the Mac. Like the table, it asks only for the lines on screen.
    /// `NSOutlineView` is not used, because it makes an entry for every row of a list as soon as the list is opened.
    struct TreeView: NSViewRepresentable {
        let editor: FileEditor
        /// Read here, so that SwiftUI updates the tree after each change.
        let revision: Int
        let theme: DSTheme
        let jump: TreeJump?

        func makeCoordinator() -> TreeController { TreeController() }

        func makeNSView(context: Context) -> NSScrollView { context.coordinator.scrollView }

        func updateNSView(_: NSScrollView, context: Context) { context.coordinator.show(editor, theme: theme, jump: jump) }
    }

    @MainActor
    final class TreeController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        private enum Column: String, CaseIterable {
            case name = "Name", value = "Value", type = "Type"
            var width: CGFloat { [.name: 280, .value: 420, .type: 90][self] ?? 100 }
            var id: NSUserInterfaceItemIdentifier { .init(rawValue) }
        }

        let scrollView = NSScrollView()
        let table = GridTable()
        private(set) var typing: CellTyping?
        private(set) var tree: JSONTree?
        private var editor: FileEditor?
        private var theme: DSTheme?
        private var revision = 0
        private var lastJump: TreeJump?

        override init() {
            super.init()
            table.dataSource = self
            table.delegate = self
            table.usesAlternatingRowBackgroundColors = false
            table.columnAutoresizingStyle = .noColumnAutoresizing
            table.gridStyleMask = [.solidHorizontalGridLineMask]
            table.style = .plain
            table.intercellSpacing = NSSize(width: 1, height: 1)
            table.allowsMultipleSelection = true
            table.allowsColumnReordering = false
            table.setAccessibilityLabel("Tree")
            for name in Column.allCases {
                let column = NSTableColumn(identifier: name.id)
                column.title = name.rawValue
                column.width = name.width
                table.addTableColumn(column)
            }
            table.target = self
            table.doubleAction = #selector(doubleClicked)
            table.onReturn = { [weak self] in self.map { $0.use($0.table.selectedRow) } }
            table.onDelete = { [weak self] in self?.deleteSelected() }
            table.onSide = { [weak self] isRight in self?.moveSideways(isRight) }
            let menu = NSMenu()
            menu.delegate = self
            menu.autoenablesItems = false
            table.menu = menu
            scrollView.documentView = table
            scrollView.hasVerticalScroller = true
            scrollView.hasHorizontalScroller = true
        }

        func show(_ editor: FileEditor, theme: DSTheme, jump: TreeJump?) {
            let isNewFile = self.editor !== editor
            if isNewFile {
                typing?.close()
                tree = nil
                lastJump = nil
                self.editor = editor
                editor.finishTyping = { [weak self] in self?.typing?.finish() ?? true }
                editor.focusTable = { [weak self] in if let table = self?.table { table.window?.makeFirstResponder(table) } }
                editor.selectedRows = { [weak self] in self?.selectedNodes.compactMap { self?.tree?.file.row(around: $0) } ?? [] }
            }
            if isNewFile || self.theme != theme || revision != editor.revision {
                self.theme = theme
                table.backgroundColor = theme.platformColor("bg")
                table.styleHeader(theme)
                table.gridColor = theme.platformColor("border")
                table.rowHeight = GridMetrics.rowHeight(fontSize: theme.size("ui-size"))
                refresh()
                if isNewFile { table.deselectAll(nil); table.scrollToTop() }
            }
            if let jump, jump != lastJump { reveal(jump.node) }
            lastJump = jump
        }

        /// Reads the changed file. The selected values stay selected, wherever they are now.
        private func refresh() {
            guard let editor else { return }
            let selected = selectedNodes, first = table.selectedRow
            revision = editor.revision
            if tree == nil { tree = JSONTree(editor.session.current, shown: editor.shown) } else { tree?.show(editor.session.current, shown: editor.shown) }
            table.reloadData()
            select(selected)
            // After deleting, the next line is selected.
            if table.selectedRow < 0, first >= 0 { table.selectRowIndexes([min(first, table.numberOfRows - 1)], byExtendingSelection: false) }
        }

        private var selectedNodes: [TreeNode] {
            guard let tree else { return [] }
            return table.selectedRowIndexes.filter { $0 < tree.lineCount }.map { tree[$0].node }
        }

        private func select(_ nodes: [TreeNode]) {
            guard let tree else { return }
            // Looking for thousands of values again would take longer than selecting them.
            let lines = nodes.count > 200 ? [] : nodes.filter(tree.file.isPresent).compactMap(tree.line)
            table.selectRowIndexes(IndexSet(lines), byExtendingSelection: false)
        }

        private func reveal(_ node: TreeNode) {
            guard let line = tree?.reveal(node) else { return }
            table.reloadData()
            table.scrollRowToVisible(line)
            table.selectRowIndexes([line], byExtendingSelection: false)
        }

        // MARK: Opening and closing

        func setOpen(_ line: Int, _ isOpen: Bool) {
            // Typing is ended first, because the lines below move.
            guard typing?.finish() ?? true, let node = tree?[line].node else { return }
            let selected = selectedNodes
            tree?.setOpen(node, isOpen)
            table.reloadData()
            select(selected)
            if table.selectedRow < 0 { table.selectRowIndexes([line], byExtendingSelection: false) }
        }

        private func moveSideways(_ isRight: Bool) {
            let line = table.selectedRow
            guard let tree, line >= 0 else { return }
            let current = tree[line]
            if isRight, !current.isOpen, tree.canOpen(current.node) { setOpen(line, true) } else if !isRight, current.isOpen { setOpen(line, false) } else {
                let target = isRight ? (current.isOpen && line + 1 < tree.lineCount && tree[line + 1].depth > current.depth ? line + 1 : line)
                    : tree.parentLine(of: current.node) ?? line
                table.selectRowIndexes([target], byExtendingSelection: false)
                table.scrollRowToVisible(target)
            }
        }

        // MARK: Lines

        func numberOfRows(in _: NSTableView) -> Int { tree?.lineCount ?? 0 }

        func tableView(_ table: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let tree, let theme, let column = tableColumn.flatMap({ Column(rawValue: $0.identifier.rawValue) }) else { return nil }
            let line = tree[row], font = theme.platformFont("ui-font", sizeToken: "ui-size")
            if column == .name {
                let id = NSUserInterfaceItemIdentifier("tree name")
                let cell = table.makeView(withIdentifier: id, owner: nil) as? TreeNameCell ?? TreeNameCell(identifier: id)
                cell.show(line, name: row == 0 ? editor?.name ?? "" : line.name, canOpen: tree.canOpen(line.node), color: theme.platformColor("fg"), font: font)
                cell.onToggle = { [weak self, weak table, weak cell] in
                    guard let self, let table, let cell, table.row(for: cell) >= 0 else { return }
                    let row = table.row(for: cell)
                    setOpen(row, self.tree?[row].isOpen == false)
                }
                return cell
            }
            let id = NSUserInterfaceItemIdentifier("cell")
            let cell = table.makeView(withIdentifier: id, owner: nil) as? GridCell ?? GridCell(identifier: id)
            let text = tree.text(line)
            let isMuted = column == .type || text.isContainer || text.kind == .null
            cell.show(column == .value ? text.value : Self.name(of: text.kind), color: theme.platformColor(isMuted ? "muted" : "fg"), font: font)
            return cell
        }

        private static func name(of kind: EditedFile.NodeKind) -> String {
            switch kind {
            case .object: "object"
            case .list: "list"
            case .text: "text"
            case .number: "number"
            case .truth: "true/false"
            case .null: "null"
            }
        }

        func tableView(_: NSTableView, rowViewForRow _: Int) -> NSTableRowView? {
            let view = GridRowView()
            view.color = theme?.platformColor("selection")
            return view
        }

        // MARK: Editing

        @objc private func doubleClicked() { use(table.clickedRow) }

        /// Edits a simple value, and opens or closes everything else.
        private func use(_ line: Int) {
            guard let tree, tree.lineCount > line, line >= 0 else { return }
            if tree.canOpen(tree[line].node) { setOpen(line, !tree[line].isOpen) } else { edit(line) }
        }

        /// Opens a value for typing, after the one that is open now.
        func edit(_ line: Int) {
            guard typing?.finish() ?? true, let editor, let theme, !editor.isSaving else { return }
            // What was typed last can have moved the lines.
            if revision != editor.revision { refresh() }
            guard let tree, line >= 0, line < tree.lineCount, !tree.canOpen(tree[line].node) else { return }
            let node = tree[line].node
            table.selectRowIndexes([line], byExtendingSelection: false)
            table.scrollRowToVisible(line)
            let column = table.column(withIdentifier: Column.value.id)
            table.scrollColumnToVisible(column)
            typing = CellTyping(tree.file.string(node), over: table.frameOfCell(atColumn: column, row: line), in: table, theme: theme) { [weak editor] new in
                editor?.set(node, to: new) ?? true
            } onClose: { [weak self] move in
                self?.typing = nil
                if move != .stay { self?.editNext(to: line, move) }
            }
        }

        /// The next value that can be typed over. Gives up after a while, because closed objects can follow for a million lines.
        private func editNext(to line: Int, _ move: CellTyping.Move) {
            guard let tree else { return }
            let step = move == .next ? 1 : -1
            var next = line + step
            for _ in 0 ..< 1000 where next >= 0 && next < tree.lineCount {
                if !tree.canOpen(tree[next].node) { edit(next); return }
                next += step
            }
        }

        private func deleteSelected() {
            guard let tree, let editor else { return }
            let rows = selectedNodes.compactMap(tree.file.row(of:))
            if rows.isEmpty { NSSound.beep() } else { _ = editor.deleteRows(rows) }
        }

        // MARK: Context menu

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let editor, let tree, table.clickedRow >= 0, table.clickedRow < tree.lineCount else { return }
            if !table.selectedRowIndexes.contains(table.clickedRow) { table.selectRowIndexes([table.clickedRow], byExtendingSelection: false) }
            let line = tree[table.clickedRow], rows = selectedNodes.compactMap(tree.file.row(of:)).count
            let title = tree.canOpen(line.node) ? line.isOpen ? "Close" : "Open" : "Edit Value"
            add(title, #selector(doubleClicked), isEnabled: tree.canOpen(line.node) || !editor.isSaving, to: menu)
            menu.addItem(.separator())
            add("Add Row Below", #selector(addRowBelow), isEnabled: tree.file.row(around: line.node)?.isInGrid == true && !editor.isSaving, to: menu)
            add(rows > 1 ? "Delete \(rows.formatted()) Rows" : "Delete Row", #selector(deleteFromMenu), isEnabled: rows > 0 && !editor.isSaving, to: menu)
        }

        private func add(_ title: String, _ action: Selector, isEnabled: Bool, to menu: NSMenu) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = isEnabled
            menu.addItem(item)
        }

        @objc private func addRowBelow() {
            guard let tree, table.clickedRow >= 0, table.clickedRow < tree.lineCount else { return }
            editor?.addRow(after: tree.file.row(around: tree[table.clickedRow].node))
        }

        @objc private func deleteFromMenu() { deleteSelected() }
    }

    /// A name with the triangle that opens it, moved to the right for each level.
    final class TreeNameCell: NSTableCellView {
        private static let step: CGFloat = 16

        var onToggle: () -> Void = {}
        let triangle = NSButton()
        private let label = NSTextField(labelWithString: "")
        private var start = NSLayoutConstraint()

        init(identifier: NSUserInterfaceItemIdentifier) {
            super.init(frame: .zero)
            self.identifier = identifier
            triangle.bezelStyle = .disclosure
            triangle.setButtonType(.pushOnPushOff)
            triangle.title = ""
            triangle.target = self
            triangle.action = #selector(toggle)
            label.lineBreakMode = .byTruncatingTail
            for view in [triangle, label] { view.translatesAutoresizingMaskIntoConstraints = false; addSubview(view) }
            textField = label
            start = triangle.leadingAnchor.constraint(equalTo: leadingAnchor, constant: GridMetrics.padding)
            NSLayoutConstraint.activate([
                start,
                triangle.widthAnchor.constraint(equalToConstant: 14),
                triangle.centerYAnchor.constraint(equalTo: centerYAnchor),
                label.leadingAnchor.constraint(equalTo: triangle.trailingAnchor, constant: 4),
                label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -GridMetrics.padding),
                label.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }

        @available(*, unavailable) required init?(coder _: NSCoder) { nil }

        func show(_ line: JSONTree.Line, name: String, canOpen: Bool, color: NSColor, font: NSFont) {
            // Very deep levels stay inside the column.
            start.constant = GridMetrics.padding + min(CGFloat(line.depth), 40) * Self.step
            triangle.isHidden = !canOpen
            triangle.state = line.isOpen ? .on : .off
            triangle.setAccessibilityLabel(line.isOpen ? "Close \(name)" : "Open \(name)")
            label.stringValue = name
            label.textColor = color
            label.font = font
        }

        @objc private func toggle() { onToggle() }
    }

    extension FileEditor {
        /// Changes one value of the tree. Returns false if the text was refused; the user is told why.
        func set(_ node: TreeNode, to text: String) -> Bool { change { try $0.set(node, to: text) } != nil }
    }
#endif
