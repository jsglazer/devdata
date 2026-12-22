/// The lines of a JSON tree with some values opened. Only opened values have their contents listed, so a list of a million rows costs nothing while it is
/// closed,
/// and no more than one number for each row when it is open.
public struct JSONTree: Sendable {
    public struct Line: Sendable, Equatable {
        public let node: TreeNode
        /// How far inside it is, from 0.
        public let depth: Int
        /// The name in an object, or the number in a list.
        public let name: String
        public let isOpen: Bool
    }

    /// The rows that the filter leaves in the table of the grid, and where they are in the whole table.
    public struct Shown: Sendable {
        public let rows: [RowID]
        public let positions: [Int]
        public init(rows: [RowID], positions: [Int]) { self.rows = rows; self.positions = positions }
    }

    private struct Branch: Sendable {
        let children: TreeChildren
        /// The opened children: which one, the line it is on, and what is in it. Lines count from the first child.
        let open: [(index: Int, line: Int, branch: Branch)]
        let lineCount: Int
    }

    public private(set) var file: EditedFile
    public private(set) var shown: Shown?
    private var opened: Set<TreeNode>
    private var root: Branch?

    /// Starts with the outermost value open.
    public init(_ file: EditedFile, shown: Shown? = nil) {
        self.file = file
        self.shown = shown
        opened = [file.original.root]
        update()
    }

    /// Shows a later state of the same file. What is open stays open.
    public mutating func show(_ file: EditedFile, shown: Shown?) {
        self.file = file
        self.shown = shown
        update()
    }

    private mutating func update() { root = branch(file.original.root) }

    private func branch(_ node: TreeNode) -> Branch? {
        guard opened.contains(node) else { return nil }
        let children = TreeChildren(of: node, in: file, shown: shown?.rows)
        var open: [(index: Int, line: Int, branch: Branch)] = [], added = 0
        for index in children.positions(of: opened) {
            guard let branch = branch(children.child(index)) else { continue }
            open.append((index, index + added, branch))
            added += branch.lineCount
        }
        return Branch(children: children, open: open, lineCount: children.count + added)
    }

    public var lineCount: Int { 1 + (root?.lineCount ?? 0) }

    public subscript(line: Int) -> Line {
        guard line > 0, var branch = root else { return Line(node: file.original.root, depth: 0, name: "", isOpen: root != nil) }
        var rest = line - 1, depth = 1, parent = file.original.root
        while true {
            // The last opened child that starts at or before the line.
            var low = 0, high = branch.open.count
            while low < high {
                let middle = (low + high) / 2
                if branch.open[middle].line <= rest { low = middle + 1 } else { high = middle }
            }
            var index = rest, isOpen = false
            if low > 0 {
                let open = branch.open[low - 1]
                if rest > open.line, rest <= open.line + open.branch.lineCount {
                    rest -= open.line + 1
                    parent = branch.children.child(open.index)
                    branch = open.branch
                    depth += 1
                    continue
                }
                isOpen = rest == open.line
                index = isOpen ? open.index : open.index + rest - open.line - open.branch.lineCount
            }
            let node = branch.children.child(index)
            return Line(node: node, depth: depth, name: file.name(of: node) ?? number(index, in: parent), isOpen: isOpen)
        }
    }

    /// Items count from 1. A filtered row keeps its number in the table.
    private func number(_ index: Int, in parent: TreeNode) -> String {
        if let shown, file.isGridList(parent) { return String(shown.positions[index] + 1) }
        return String(index + 1)
    }

    public func text(_ line: Line) -> EditedFile.NodeText { file.describe(line.node, shown: shown?.rows) }

    public func canOpen(_ node: TreeNode) -> Bool { file.problemEditing(node) == .isContainer }

    public mutating func setOpen(_ node: TreeNode, _ isOpen: Bool) {
        guard isOpen ? canOpen(node) && opened.insert(node).inserted : opened.remove(node) != nil else { return }
        update()
    }

    /// Opens everything around a value and returns its line. Nil if it is deleted or the filter hides it.
    public mutating func reveal(_ node: TreeNode) -> Int? {
        guard file.isPresent(node) else { return nil }
        let before = opened
        opened.formUnion(file.original.ancestors(of: node))
        if opened != before { update() }
        return line(of: node)
    }

    /// The line of a value, or nil if something around it is closed.
    public func line(of node: TreeNode) -> Int? {
        if node == file.original.root { return 0 }
        guard var branch = root else { return nil }
        var line = 1
        for ancestor in file.original.ancestors(of: node).dropFirst() {
            guard let index = branch.children.positions(of: [ancestor]).first, let open = branch.open.first(where: { $0.index == index }) else { return nil }
            line += open.line + 1
            branch = open.branch
        }
        guard let index = branch.children.positions(of: [node]).first else { return nil }
        return line + index + branch.open.prefix { $0.index < index }.reduce(0) { $0 + $1.branch.lineCount }
    }

    /// The line of the value around another one.
    public func parentLine(of node: TreeNode) -> Int? { file.original.ancestors(of: node).last.flatMap(line) }
}
