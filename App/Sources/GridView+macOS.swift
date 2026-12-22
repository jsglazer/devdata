#if os(macOS)
    import AppKit
    import DevDataCore
    import DevStyleKit
    import SwiftUI

    /// The table on the Mac. `NSTableView` asks only for the rows on screen.
    struct GridView: NSViewRepresentable {
        let file: DataFile
        let theme: DSTheme
        let jump: GridJump?

        func makeCoordinator() -> GridController { GridController() }

        func makeNSView(context: Context) -> NSScrollView { context.coordinator.scrollView }

        func updateNSView(_: NSScrollView, context: Context) { context.coordinator.show(file, theme: theme, jump: jump) }
    }

    @MainActor
    final class GridController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private static let numbers = NSUserInterfaceItemIdentifier("row numbers")

        let scrollView = NSScrollView()
        let table = NSTableView()
        private var file: DataFile?
        private var theme: DSTheme?
        private var lastJump: GridJump?

        override init() {
            super.init()
            table.dataSource = self
            table.delegate = self
            table.usesAlternatingRowBackgroundColors = false
            table.columnAutoresizingStyle = .noColumnAutoresizing
            table.gridStyleMask = [.solidVerticalGridLineMask, .solidHorizontalGridLineMask]
            table.style = .plain
            table.intercellSpacing = NSSize(width: 1, height: 1)
            table.setAccessibilityLabel("Table")
            scrollView.documentView = table
            scrollView.hasVerticalScroller = true
            scrollView.hasHorizontalScroller = true
        }

        func show(_ file: DataFile, theme: DSTheme, jump: GridJump?) {
            // The model makes a new value only when it opens a file, and the bytes are shared, so comparing the storage is enough.
            let isNewFile = self.file.map { !$0.isSameFile(as: file) } ?? true
            if isNewFile || self.theme != theme {
                self.file = file
                self.theme = theme
                table.backgroundColor = theme.platformColor("bg")
                table.gridColor = theme.platformColor("border")
                table.rowHeight = GridMetrics.rowHeight(fontSize: theme.size("ui-size"))
                if isNewFile { makeColumns(file.columns) }
                table.reloadData()
            }
            if let jump, jump != lastJump { table.scrollRowToVisible(jump.row) }
            lastJump = jump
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

        func numberOfRows(in _: NSTableView) -> Int { file?.rowCount ?? 0 }

        func tableView(_ table: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let file, let theme, let tableColumn else { return nil }
            let id = NSUserInterfaceItemIdentifier("cell")
            let cell = table.makeView(withIdentifier: id, owner: nil) as? GridCell ?? GridCell(identifier: id)
            if let column = Int(tableColumn.identifier.rawValue) {
                cell.show(
                    file.preview(row: row, column: column) ?? "",
                    color: theme.platformColor("fg"),
                    font: theme.platformFont("ui-font", sizeToken: "ui-size"),
                )
            } else {
                cell.show(String(row + 1), color: theme.platformColor("muted"), font: theme.platformFont("mono-font", sizeToken: "ui-size"))
            }
            return cell
        }
    }

    private final class GridCell: NSTableCellView {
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
