#if os(iOS)
    import DevDataCore
    import DevStyleKit
    import SwiftUI
    import UIKit

    /// The JSON tree on iPhone and iPad. Like the table, it asks only for the lines on screen.
    struct TreeView: UIViewRepresentable {
        let editor: FileEditor
        /// Read here, so that SwiftUI updates the tree after each change.
        let revision: Int
        let theme: DSTheme
        let jump: TreeJump?
        /// A simple value was tapped.
        let use: (TreeNode, _ name: String) -> Void

        func makeUIView(context _: Context) -> TreeScrollView { TreeScrollView() }

        func updateUIView(_ view: TreeScrollView, context _: Context) {
            view.use = use
            view.show(editor, theme: theme, jump: jump)
        }
    }

    final class TreeScrollView: UIView, UICollectionViewDataSource {
        private let layout = RowLayout()
        private(set) lazy var lines = UICollectionView(frame: .zero, collectionViewLayout: layout)
        private(set) var tree: JSONTree?
        private var editor: FileEditor?
        private var theme: DSTheme?
        private var revision = 0
        private var lastJump: TreeJump?
        private var marked: TreeNode?
        var use: (TreeNode, _ name: String) -> Void = { _, _ in }

        init() {
            super.init(frame: .zero)
            lines.dataSource = self
            lines.register(TreeCell.self, forCellWithReuseIdentifier: "line")
            lines.contentInsetAdjustmentBehavior = .never
            lines.alwaysBounceVertical = true
            lines.allowsSelection = false
            lines.accessibilityIdentifier = "tree"
            lines.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
            addSubview(lines)
        }

        @available(*, unavailable) required init?(coder _: NSCoder) { nil }

        func show(_ editor: FileEditor, theme: DSTheme, jump: TreeJump?) {
            let isNew = self.editor !== editor
            if isNew {
                self.editor = editor
                tree = nil
                marked = nil
                lastJump = nil
            }
            if isNew || revision != editor.revision || self.theme != theme {
                revision = editor.revision
                self.theme = theme
                lines.backgroundColor = theme.platformColor("bg")
                if tree == nil { tree = JSONTree(editor.session.current, shown: editor.shown) } else { tree?.show(editor.session.current, shown: editor.shown) }
                reload()
                if isNew { lines.contentOffset = .zero }
            }
            if let jump, jump != lastJump, let line = tree?.reveal(jump.node) {
                marked = jump.node
                reload()
                layoutIfNeeded()
                lines.layoutIfNeeded()
                lines.scrollToItem(at: IndexPath(item: line, section: 0), at: .centeredVertically, animated: false)
            }
            lastJump = jump
        }

        private func reload() {
            guard let theme, let tree else { return }
            // As wide as the screen, so that it scrolls up and down only.
            layout.set(rows: tree.lineCount, height: max(36, GridMetrics.rowHeight(fontSize: theme.size("ui-size"))), width: bounds.width)
            lines.reloadData()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard lines.frame != bounds else { return }
            lines.frame = bounds
            reload()
        }

        @objc private func tapped(_ gesture: UITapGestureRecognizer) {
            if let line = lines.indexPathForItem(at: gesture.location(in: lines))?.item { tap(line) }
        }

        /// Opens or closes an object or list, and shows any other value in full.
        func tap(_ line: Int) {
            guard let tree, line < tree.lineCount else { return }
            let current = tree[line]
            marked = current.node
            if tree.canOpen(current.node) { self.tree?.setOpen(current.node, !current.isOpen) }
            reload()
            if !tree.canOpen(current.node) { use(current.node, current.name.isEmpty ? editor?.name ?? "" : current.name) }
        }

        func collectionView(_: UICollectionView, numberOfItemsInSection _: Int) -> Int { tree?.lineCount ?? 0 }

        func collectionView(_ view: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
            let cell = view.dequeueReusableCell(withReuseIdentifier: "line", for: path)
            guard let tree, let theme, let cell = cell as? TreeCell else { return cell }
            let line = tree[path.item]
            cell.show(
                line, name: path.item == 0 ? editor?.name ?? "" : line.name, text: tree.text(line),
                isMarked: line.node == marked, theme: theme,
            )
            cell.onActivate = { [weak self] in self?.tap(path.item) }
            return cell
        }
    }

    /// One line: the name and the value, moved to the right for each level.
    final class TreeCell: UICollectionViewCell {
        private static let step: CGFloat = 14
        private let triangle = UIImageView(), label = UILabel()
        private var start = NSLayoutConstraint()
        var onActivate: () -> Void = {}

        override init(frame: CGRect) {
            super.init(frame: frame)
            isAccessibilityElement = true
            triangle.contentMode = .center
            triangle.preferredSymbolConfiguration = .init(pointSize: 11, weight: .semibold)
            label.lineBreakMode = .byTruncatingTail
            let border = UIView()
            for view in [triangle, label, border] { view.translatesAutoresizingMaskIntoConstraints = false; contentView.addSubview(view) }
            self.border = border
            start = triangle.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: GridMetrics.padding)
            NSLayoutConstraint.activate([
                start,
                triangle.widthAnchor.constraint(equalToConstant: 16),
                triangle.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
                label.leadingAnchor.constraint(equalTo: triangle.trailingAnchor, constant: 4),
                label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -GridMetrics.padding),
                label.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
                border.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                border.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
                border.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
                border.heightAnchor.constraint(equalToConstant: 0.5),
            ])
        }

        private var border = UIView()

        @available(*, unavailable) required init?(coder _: NSCoder) { nil }

        func show(_ line: JSONTree.Line, name: String, text: EditedFile.NodeText, isMarked: Bool, theme: DSTheme) {
            // Very deep levels stay on the screen.
            start.constant = GridMetrics.padding + min(CGFloat(line.depth), 12) * Self.step
            triangle.image = text.isContainer ? UIImage(systemName: line.isOpen ? "chevron.down" : "chevron.right") : nil
            triangle.tintColor = theme.platformColor("muted")
            let font = theme.platformFont("ui-font", sizeToken: "ui-size"), isMuted = text.isContainer || text.kind == .null
            let content = NSMutableAttributedString(string: name + "   ", attributes: [.font: font, .foregroundColor: theme.platformColor("accent")])
            content.append(NSAttributedString(string: text.value, attributes: [.font: font, .foregroundColor: theme.platformColor(isMuted ? "muted" : "fg")]))
            label.attributedText = content
            contentView.backgroundColor = theme.platformColor(isMarked ? "selection" : "bg")
            border.backgroundColor = theme.platformColor("border")
            accessibilityLabel = "\(name): \(text.value)"
            accessibilityValue = text.isContainer ? line.isOpen ? "open" : "closed" : nil
            accessibilityTraits = .button
        }

        override func accessibilityActivate() -> Bool { onActivate(); return true }
    }
#endif
