#if os(iOS)
    import DevDataCore
    import DevDataSQL
    import DevStyleKit
    import SwiftUI
    import UIKit

    /// The rows of a table as they are at one moment: of the open file, or of an SQL result.
    struct GridRows {
        /// What is shown. A new one starts at the top.
        let source: AnyHashable
        /// Another state of the same source.
        var revision = 0
        let columns: [String]
        let count: Int
        /// The number in front of a row, from 1.
        var number: (Int) -> Int = { $0 + 1 }
        /// The start of a cell on one line, or nil if there is no value.
        let text: (_ row: Int, _ column: Int) -> String?
        /// Shown in place of no value.
        var missing: String?
    }

    extension GridRows {
        @MainActor
        init(_ editor: FileEditor) {
            // Both are values, so nothing can change them while they are drawn.
            let file = editor.session.current, shown = editor.shown
            self.init(
                source: editor.id, revision: editor.revision, columns: file.original.columns, count: shown?.rows.count ?? file.rowCount,
                number: { (shown?.positions[$0] ?? $0) + 1 }, text: { file.preview(shown?.rows[$0] ?? file.row(at: $0), column: $1) },
            )
        }

        init(_ result: QueryResult, number: Int) {
            self.init(source: number, columns: result.columns, count: result.rowCount, text: { result.preview(row: $0, column: $1) }, missing: "NULL")
        }
    }

    /// The table on iPhone and iPad: a collection view with one item per row. Each row draws only the columns on screen.
    struct GridView: UIViewRepresentable {
        let rows: GridRows
        let theme: DSTheme
        /// One can come from the toolbar and one from the last change.
        var jumps: [GridJump?] = []
        /// A cell was tapped.
        let use: (_ row: Int, _ column: Int) -> Void

        func makeUIView(context _: Context) -> GridScrollView { GridScrollView() }

        func updateUIView(_ view: GridScrollView, context _: Context) {
            view.use = use
            view.show(rows, theme: theme, jumps: jumps.compactMap(\.self))
        }
    }

    /// What a row needs to draw itself.
    struct GridContent {
        let rows: GridRows
        let theme: DSTheme
        let font: UIFont
        let rowHeight: CGFloat
        var columns: [String] { rows.columns }

        @MainActor
        init(_ rows: GridRows, theme: DSTheme) {
            self.rows = rows
            self.theme = theme
            font = theme.platformFont("ui-font", sizeToken: "ui-size")
            // High enough for a finger.
            rowHeight = max(34, GridMetrics.rowHeight(fontSize: font.pointSize))
        }

        /// The column at a place on screen. Nil for the row number and beside the last column.
        func column(at x: CGFloat, offset: CGFloat) -> Int? {
            guard x >= GridMetrics.numberWidth else { return nil }
            let column = Int((x - GridMetrics.numberWidth + offset) / GridMetrics.columnWidth)
            return columns.indices.contains(column) ? column : nil
        }

        var width: CGFloat { GridMetrics.numberWidth + CGFloat(columns.count) * GridMetrics.columnWidth }

        /// Draws one line of the table: the visible columns, and on top of them the row number, which does not scroll sideways.
        func draw(number: String, offset: CGFloat, in bounds: CGRect, isHeader: Bool = false, isMarked: Bool = false, text: (Int) -> String?) {
            guard let context = UIGraphicsGetCurrentContext() else { return }
            func fill(_ rect: CGRect, _ colors: [String]) {
                for color in isHeader ? GridMetrics.headerColors : colors {
                    context.setFillColor(theme.platformColor(color).cgColor)
                    context.fill(rect)
                }
            }
            fill(bounds, isMarked ? ["bg", "selection"] : ["bg"])
            let first = max(0, Int(offset / GridMetrics.columnWidth))
            var x = GridMetrics.numberWidth + CGFloat(first) * GridMetrics.columnWidth - offset
            for column in first ..< max(first, columns.count) where x < bounds.width {
                let value = text(column)
                drawText(value ?? rows.missing ?? "", x: x, width: GridMetrics.columnWidth, height: bounds.height, color: value == nil ? "muted" : "fg")
                line(CGRect(x: x + GridMetrics.columnWidth - 0.5, y: 0, width: 0.5, height: bounds.height), context)
                x += GridMetrics.columnWidth
            }
            fill(CGRect(x: 0, y: 0, width: GridMetrics.numberWidth, height: bounds.height), ["panel"])
            drawText(number, x: 0, width: GridMetrics.numberWidth, height: bounds.height, color: "muted")
            line(CGRect(x: 0, y: bounds.height - 0.5, width: bounds.width, height: 0.5), context)
        }

        private func line(_ rect: CGRect, _ context: CGContext) {
            context.setFillColor(theme.platformColor("border").cgColor)
            context.fill(rect)
        }

        private func drawText(_ text: String, x: CGFloat, width: CGFloat, height: CGFloat, color: String) {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            let box = CGRect(x: x + GridMetrics.padding, y: (height - font.lineHeight) / 2, width: width - 2 * GridMetrics.padding, height: font.lineHeight)
            (text as NSString).draw(in: box, withAttributes: [.font: font, .foregroundColor: theme.platformColor(color), .paragraphStyle: style])
        }
    }

    final class GridScrollView: UIView, UICollectionViewDataSource, UICollectionViewDelegate {
        private let layout = RowLayout()
        private(set) lazy var rows = UICollectionView(frame: .zero, collectionViewLayout: layout)
        private let header = GridHeader()
        private var content: GridContent?
        private var lastJumps: [GridJump] = []
        /// The row that was tapped or changed last.
        private var marked: Int?
        var use: (_ row: Int, _ column: Int) -> Void = { _, _ in }

        init() {
            super.init(frame: .zero)
            rows.dataSource = self
            rows.delegate = self
            rows.register(RowCell.self, forCellWithReuseIdentifier: "row")
            rows.contentInsetAdjustmentBehavior = .never
            rows.isDirectionalLockEnabled = true
            rows.accessibilityIdentifier = "table"
            rows.allowsSelection = false
            rows.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
            addSubview(rows)
            addSubview(header)
        }

        @available(*, unavailable) required init?(coder _: NSCoder) { nil }

        func show(_ new: GridRows, theme: DSTheme, jumps: [GridJump] = []) {
            let isNew = content?.rows.source != new.source
            if isNew || content?.rows.revision != new.revision || content?.theme != theme {
                if isNew || content?.rows.count != new.count { marked = nil }
                let new = GridContent(new, theme: theme)
                content = new
                header.content = new
                rows.backgroundColor = theme.platformColor("bg")
                layout.set(rows: new.rows.count, height: new.rowHeight, width: new.width)
                rows.reloadData()
                if isNew { rows.contentOffset = .zero }
                setNeedsLayout()
            }
            // A view that has just been made has not shown the one from the last change, which can be old by now.
            if isNew { lastJumps = jumps.filter(\.selects) }
            for jump in jumps where !lastJumps.contains(jump) && jump.row < new.count {
                layoutIfNeeded()
                rows.layoutIfNeeded()
                if jump.selects { mark(jump.row) }
                rows.scrollToItem(at: IndexPath(item: jump.row, section: 0), at: .centeredVertically, animated: false)
            }
            lastJumps = jumps
        }

        private func mark(_ row: Int) {
            marked = row
            for case let cell as RowCell in rows.visibleCells { cell.isMarked = cell.row == row }
        }

        @objc private func tapped(_ gesture: UITapGestureRecognizer) { tap(at: gesture.location(in: rows)) }

        /// - Parameter point: in the whole table.
        func tap(at point: CGPoint) {
            guard let content, let row = rows.indexPathForItem(at: point)?.item else { return }
            mark(row)
            let offset = rows.contentOffset.x
            if let column = content.column(at: point.x - offset, offset: offset) { use(row, column) }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let height = content?.rowHeight ?? 0
            header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: height)
            rows.frame = CGRect(x: 0, y: height, width: bounds.width, height: max(0, bounds.height - height))
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) { header.offset = scrollView.contentOffset.x }

        func collectionView(_: UICollectionView, numberOfItemsInSection _: Int) -> Int { content?.rows.count ?? 0 }

        func collectionView(_ view: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
            let cell = view.dequeueReusableCell(withReuseIdentifier: "row", for: path)
            if let content { (cell as? RowCell)?.show(content, row: path.item, isMarked: path.item == marked) { [weak self] in self?.use($0, $1) } }
            return cell
        }
    }

    /// Rows of one height, computed when asked for. Nothing is stored per row. Each row is as wide as the screen and follows sideways scrolling.
    final class RowLayout: UICollectionViewLayout {
        final class Attributes: UICollectionViewLayoutAttributes {
            /// Layout attributes are used on the main thread only, but UIKit declares `isEqual` for any thread.
            nonisolated(unsafe) var offset: CGFloat = 0

            override func copy(with zone: NSZone? = nil) -> Any {
                let copy = super.copy(with: zone)
                (copy as? Attributes)?.offset = offset
                return copy
            }

            override func isEqual(_ other: Any?) -> Bool {
                guard super.isEqual(other), let other = other as? Attributes else { return false }
                return other.offset == offset
            }
        }

        private var rows = 0, height: CGFloat = 1, width: CGFloat = 0

        func set(rows: Int, height: CGFloat, width: CGFloat) {
            self.rows = rows
            self.height = height
            self.width = width
            invalidateLayout()
        }

        override static var layoutAttributesClass: AnyClass { Attributes.self }
        override var collectionViewContentSize: CGSize { CGSize(width: width, height: CGFloat(rows) * height) }

        override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
            let first = max(0, Int(rect.minY / height)), end = min(rows, Int((rect.maxY / height).rounded(.up)))
            guard first < end else { return [] }
            return (first ..< end).compactMap { layoutAttributesForItem(at: IndexPath(item: $0, section: 0)) }
        }

        override func layoutAttributesForItem(at path: IndexPath) -> UICollectionViewLayoutAttributes? {
            let attributes = Attributes(forCellWith: path)
            let bounds = collectionView?.bounds ?? .zero
            attributes.frame = CGRect(x: bounds.minX, y: CGFloat(path.item) * height, width: bounds.width, height: height)
            attributes.offset = bounds.minX
            return attributes
        }

        override func shouldInvalidateLayout(forBoundsChange new: CGRect) -> Bool {
            new.minX != collectionView?.bounds.minX || new.width != collectionView?.bounds.width
        }
    }

    final class RowCell: UICollectionViewCell {
        private(set) var row = 0
        private var content: GridContent?
        private var offset: CGFloat = 0
        private var use: (Int, Int) -> Void = { _, _ in }
        var isMarked = false { didSet { if isMarked != oldValue { setNeedsDisplay() } } }

        override init(frame: CGRect) {
            super.init(frame: frame)
            isOpaque = true
            contentMode = .redraw
            isAccessibilityElement = true
        }

        @available(*, unavailable) required init?(coder _: NSCoder) { nil }

        func show(_ content: GridContent, row: Int, isMarked: Bool, use: @escaping (_ row: Int, _ column: Int) -> Void) {
            self.content = content
            self.row = row
            self.isMarked = isMarked
            self.use = use
            setNeedsDisplay()
        }

        override var accessibilityLabel: String? {
            get {
                guard let content else { return nil }
                let values = content.columns.indices.prefix(20)
                    .map { "\(content.columns[$0]) \((content.rows.text(row, $0) ?? content.rows.missing ?? "").prefix(40))" }
                return "Row \(content.rows.number(row)): " + values.joined(separator: ", ")
            }
            set {}
        }

        /// The columns cannot be tapped one by one with VoiceOver, because the row is drawn as a whole.
        override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
            get {
                content.map { content in
                    content.columns.indices.prefix(20).map { column in
                        UIAccessibilityCustomAction(name: "Open \(content.columns[column])") { [weak self] _ in
                            guard let self else { return false }
                            use(row, column)
                            return true
                        }
                    }
                }
            }
            set {}
        }

        override func apply(_ attributes: UICollectionViewLayoutAttributes) {
            super.apply(attributes)
            guard let new = (attributes as? RowLayout.Attributes)?.offset, new != offset else { return }
            offset = new
            setNeedsDisplay()
        }

        override func draw(_: CGRect) {
            guard let content else { return }
            content.draw(number: String(content.rows.number(row)), offset: offset, in: bounds, isMarked: isMarked) { content.rows.text(row, $0) }
        }
    }

    private final class GridHeader: UIView {
        var content: GridContent? { didSet { setNeedsDisplay() } }
        var offset: CGFloat = 0 { didSet { if offset != oldValue { setNeedsDisplay() } } }

        override init(frame: CGRect) {
            super.init(frame: frame)
            contentMode = .redraw
        }

        @available(*, unavailable) required init?(coder _: NSCoder) { nil }

        override func draw(_: CGRect) {
            content?.draw(number: "#", offset: offset, in: bounds, isHeader: true) { content?.columns[$0] }
        }
    }
#endif
