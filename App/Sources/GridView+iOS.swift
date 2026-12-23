#if os(iOS)
    import DevDataCore
    import DevStyleKit
    import SwiftUI
    import UIKit

    /// The table on iPhone and iPad: a collection view with one item per row. Each row draws only the columns on screen.
    struct GridView: UIViewRepresentable {
        let file: DataFile
        let theme: DSTheme
        let jump: GridJump?

        func makeUIView(context _: Context) -> GridScrollView { GridScrollView() }

        func updateUIView(_ view: GridScrollView, context _: Context) { view.show(file, theme: theme, jump: jump) }
    }

    /// What a row needs to draw itself.
    struct GridContent {
        let file: DataFile
        let columns: [String]
        let theme: DSTheme
        let font: UIFont
        let rowHeight: CGFloat

        init(file: DataFile, theme: DSTheme) {
            self.file = file
            self.theme = theme
            columns = file.columns
            font = theme.platformFont("ui-font", sizeToken: "ui-size")
            rowHeight = GridMetrics.rowHeight(fontSize: font.pointSize)
        }

        var width: CGFloat { GridMetrics.numberWidth + CGFloat(columns.count) * GridMetrics.columnWidth }

        /// Draws one line of the table: the visible columns, and on top of them the row number, which does not scroll sideways.
        func draw(number: String, offset: CGFloat, in bounds: CGRect, isHeader: Bool = false, text: (Int) -> String?) {
            guard let context = UIGraphicsGetCurrentContext() else { return }
            func fill(_ rect: CGRect, _ colors: [String]) {
                for color in isHeader ? GridMetrics.headerColors : colors {
                    context.setFillColor(theme.platformColor(color).cgColor)
                    context.fill(rect)
                }
            }
            fill(bounds, ["bg"])
            let first = max(0, Int(offset / GridMetrics.columnWidth))
            var x = GridMetrics.numberWidth + CGFloat(first) * GridMetrics.columnWidth - offset
            for column in first ..< max(first, columns.count) where x < bounds.width {
                drawText(text(column) ?? "", x: x, width: GridMetrics.columnWidth, height: bounds.height, color: "fg")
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
        private var lastJump: GridJump?

        init() {
            super.init(frame: .zero)
            rows.dataSource = self
            rows.delegate = self
            rows.register(RowCell.self, forCellWithReuseIdentifier: "row")
            rows.contentInsetAdjustmentBehavior = .never
            rows.isDirectionalLockEnabled = true
            rows.accessibilityIdentifier = "table"
            addSubview(rows)
            addSubview(header)
        }

        @available(*, unavailable) required init?(coder _: NSCoder) { nil }

        func show(_ file: DataFile, theme: DSTheme, jump: GridJump?) {
            let isNewFile = content.map { !$0.file.isSameFile(as: file) } ?? true
            if isNewFile || content?.theme != theme {
                let new = GridContent(file: file, theme: theme)
                content = new
                header.content = new
                rows.backgroundColor = theme.platformColor("bg")
                layout.set(rows: file.rowCount, height: new.rowHeight, width: new.width)
                rows.reloadData()
                if isNewFile { rows.contentOffset = .zero }
                setNeedsLayout()
            }
            if let jump, jump != lastJump {
                rows.layoutIfNeeded()
                rows.scrollToItem(at: IndexPath(item: jump.row, section: 0), at: .centeredVertically, animated: false)
            }
            lastJump = jump
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let height = content?.rowHeight ?? 0
            header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: height)
            rows.frame = CGRect(x: 0, y: height, width: bounds.width, height: max(0, bounds.height - height))
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) { header.offset = scrollView.contentOffset.x }

        func collectionView(_: UICollectionView, numberOfItemsInSection _: Int) -> Int { content?.file.rowCount ?? 0 }

        func collectionView(_ view: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
            let cell = view.dequeueReusableCell(withReuseIdentifier: "row", for: path)
            if let content { (cell as? RowCell)?.show(content, row: path.item) }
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

        override init(frame: CGRect) {
            super.init(frame: frame)
            isOpaque = true
            contentMode = .redraw
            isAccessibilityElement = true
        }

        @available(*, unavailable) required init?(coder _: NSCoder) { nil }

        func show(_ content: GridContent, row: Int) {
            self.content = content
            self.row = row
            setNeedsDisplay()
        }

        override var accessibilityLabel: String? {
            get {
                guard let content else { return nil }
                let values = content.columns.indices.prefix(20).map { "\(content.columns[$0]) \(content.file.preview(row: row, column: $0, limit: 40) ?? "")" }
                return "Row \(row + 1): " + values.joined(separator: ", ")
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
            content?.draw(number: String(row + 1), offset: offset, in: bounds) { content?.file.preview(row: row, column: $0) }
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
