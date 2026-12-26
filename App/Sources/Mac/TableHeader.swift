#if os(macOS)
    import AppKit
    import DevStyleKit

    /// The row with the column names, in a colour of its own.
    final class TableHeader: NSTableHeaderView {
        var theme: DSTheme? { didSet { needsDisplay = true } }
        /// The context menu of a column, by its place in the table.
        var menuOfColumn: ((_ place: Int) -> NSMenu?)?

        override func menu(for event: NSEvent) -> NSMenu? {
            let place = column(at: convert(event.locationInWindow, from: nil))
            return place < 0 ? nil : menuOfColumn?(place)
        }

        override func draw(_ dirty: NSRect) {
            guard let theme, let tableView else { super.draw(dirty); return }
            for color in GridMetrics.headerColors {
                theme.platformColor(color).setFill()
                dirty.intersection(bounds).fill(using: .sourceOver)
            }
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            for index in tableView.tableColumns.indices {
                let frame = headerRect(ofColumn: index)
                guard frame.intersects(dirty) else { continue }
                let column = tableView.tableColumns[index]
                let font = column.headerCell.font ?? .systemFont(ofSize: NSFont.smallSystemFontSize)
                let title = NSAttributedString(string: column.title, attributes: [
                    .font: font, .foregroundColor: theme.platformColor("fg"), .paragraphStyle: style,
                ])
                let height = title.size().height
                title.draw(in: NSRect(
                    x: frame.minX + GridMetrics.padding, y: frame.midY - height / 2, width: max(0, frame.width - 2 * GridMetrics.padding), height: height,
                ))
                theme.platformColor("border").setFill()
                NSRect(x: frame.maxX - 1, y: frame.minY, width: 1, height: frame.height).fill()
            }
            theme.platformColor("border").setFill()
            NSRect(x: dirty.minX, y: isFlipped ? bounds.maxY - 1 : bounds.minY, width: dirty.width, height: 1).fill()
        }
    }

    extension NSTableView {
        func styleHeader(_ theme: DSTheme) {
            if let header = headerView as? TableHeader { header.theme = theme; return }
            guard let old = headerView else { return }
            let header = TableHeader(frame: old.frame)
            header.theme = theme
            headerView = header
        }
    }
#endif
