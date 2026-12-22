/// One line of the JSON tree, whatever its place is now.
public enum TreeNode: Hashable, Sendable {
    /// A value of the file, or one that SQL or the user has filled in for a missing name.
    case value(ValueID)
    /// A row that was added, and its values.
    case addedRow(RowID)
    case addedCell(RowID, column: Int)
}

public extension EditedFile {
    enum NodeKind: Sendable, Equatable { case object, list, text, number, truth, null }

    /// What the tree shows for one value.
    struct NodeText: Sendable, Equatable {
        public let kind: NodeKind
        /// The start of the value on one line, or how much an object or list holds.
        public let value: String
        public var isContainer: Bool { kind == .object || kind == .list }
    }

    /// The row of a table that is exactly this value.
    func row(of node: TreeNode) -> RowID? {
        switch node {
        case let .value(id): original.exactRow(id)
        case let .addedRow(row): row
        case .addedCell: nil
        }
    }

    func isPresent(_ node: TreeNode) -> Bool {
        switch node {
        case let .value(id): original.row(of: id).map(isPresent) ?? true && type(of: id) != .missing
        case let .addedRow(row), let .addedCell(row, _): isPresent(row)
        }
    }

    /// The exact text of a simple value, for typing.
    func string(_ node: TreeNode) -> String {
        switch node {
        case let .value(id): string(id)
        case .addedRow: ""
        case let .addedCell(row, column): text(row, column: column) ?? ""
        }
    }

    func problemEditing(_ node: TreeNode) -> EditProblem? { kind(of: node).map { $0 == .object || $0 == .list } == false ? nil : .isContainer }

    /// The name of a value in its object. Nil for an item of a list and for the outermost value.
    internal func name(of node: TreeNode) -> String? {
        switch node {
        case let .value(id):
            if let place = original.missingPlace(id) { return original.jsonName(ofColumn: place.column, table: place.row.table) }
            guard case let .json(index, _) = original.content, index.nodes[id.number].key != JSONNode.noKey else { return nil }
            return index.key(id.number, in: original.text)
        case .addedRow: return nil
        case let .addedCell(_, column): return original.jsonName(ofColumn: column, table: 0)
        }
    }

    internal func kind(of node: TreeNode) -> NodeKind? {
        let type: ValueType
        switch node {
        case let .value(id):
            type = self.type(of: id)
            if type == .container { return original.isList(id) ? .list : .object }
        case .addedRow: return .object
        case let .addedCell(row, column): type = self.type(row, column: column)
        }
        return switch type {
        case .text: .text
        case .number: .number
        case .truth: .truth
        case .null: .null
        case .field, .missing, .container: nil
        }
    }

    /// - Parameter shown: the rows that the filter leaves, used for the table of the grid.
    func describe(_ node: TreeNode, shown: [RowID]? = nil) -> NodeText {
        let kind = kind(of: node) ?? .null
        guard kind == .object || kind == .list else {
            if case let .value(id) = node, id.number >= 0, edits[id] == nil { return NodeText(kind: kind, value: original.preview(id, limit: 200)) }
            return NodeText(kind: kind, value: DataFile.preview(string(node), limit: 200))
        }
        let children = TreeChildren(of: node, in: self, shown: nil), count = children.count
        guard kind == .object else {
            let total = "\(count) \(count == 1 ? "item" : "items")"
            guard let shown, isGridList(node) else { return NodeText(kind: kind, value: total) }
            return NodeText(kind: kind, value: "\(shown.count) of \(total)")
        }
        // The first simple values, to tell the rows of a list apart without opening them.
        let values = (0 ..< min(count, 12)).lazy.map(children.child).compactMap { child -> String? in
            guard let kind = self.kind(of: child), kind != .object, kind != .list, kind != .null else { return nil }
            return "\(name(of: child) ?? ""): \(describe(child).value)"
        }
        .prefix(5)
        return NodeText(
            kind: kind,
            value: count == 0 ? "empty" : values.isEmpty ? "\(count) \(count == 1 ? "name" : "names")" : values.joined(separator: " · "),
        )
    }

    internal func isGridList(_ node: TreeNode) -> Bool {
        if case let .value(id) = node { original.table(ofList: id) == 0 } else { false }
    }

    /// The names of rows that were not there in the file and are filled in now.
    fileprivate func filledCells(_ row: RowID) -> [TreeNode] {
        guard !edits.isEmpty else { return [] }
        return (0 ..< original.columnCount(of: row.table)).compactMap { column in
            let id = original.cell(row, column: column)
            return id.number < 0 && edits[id] != nil ? .value(id) : nil
        }
    }
}

/// The values directly inside another one. Holds at most one number for each.
enum TreeChildren {
    /// The table of the grid while it is as in the file.
    case allRows(Int, DataFile)
    case rows([RowID], DataFile)
    case values([UInt32])
    case few([TreeNode])

    init(of node: TreeNode, in file: EditedFile, shown: [RowID]?) {
        let original = file.original
        switch node {
        case let .addedRow(row):
            self = .few((0 ..< file.columnCount).filter { file.type(row, column: $0) != .missing }.map { .addedCell(row, column: $0) })
        case .addedCell: self = .few([])
        case let .value(id):
            guard id.number >= 0, case let .json(index, _) = original.content else { self = .few([]); return }
            if let table = original.table(ofList: id) {
                if table == 0, let shown { self = .rows(shown, original) } else {
                    self = table == 0 && file.isInOriginalOrder ? .allRows(original.rowCount, original) : .rows(file.rows(of: table), original)
                }
                return
            }
            let filled = original.exactRow(id).map(file.filledCells) ?? []
            if filled.isEmpty { self = .values(index.children(id.number).map(UInt32.init)) } else {
                self = .few(index.children(id.number).map { .value(ValueID(number: $0)) } + filled)
            }
        }
    }

    var count: Int {
        switch self {
        case let .allRows(count, _): count
        case let .rows(rows, _): rows.count
        case let .values(values): values.count
        case let .few(nodes): nodes.count
        }
    }

    func child(_ index: Int) -> TreeNode {
        switch self {
        case let .allRows(_, file): file.node(of: RowID(original: index)) ?? .addedRow(RowID(original: index))
        case let .rows(rows, file): file.node(of: rows[index]) ?? .addedRow(rows[index])
        case let .values(values): .value(ValueID(number: Int(values[index])))
        case let .few(nodes): nodes[index]
        }
    }

    /// Where some values are in here, in order. Those that are not here are left out.
    func positions(of wanted: Set<TreeNode>) -> [Int] {
        guard !wanted.isEmpty else { return [] }
        switch self {
        case let .allRows(_, file):
            return wanted.compactMap { node in
                guard case let .value(id) = node, let row = file.exactRow(id), row.table == 0 else { return nil }
                return row.number
            }
            .sorted()
        case let .rows(rows, file):
            let wanted = Set(wanted.compactMap { node -> RowID? in
                switch node {
                case let .value(id): file.exactRow(id)
                case let .addedRow(row): row
                case .addedCell: nil
                }
            })
            return wanted.isEmpty ? [] : rows.indices.filter { wanted.contains(rows[$0]) }
        case let .values(values):
            return wanted.compactMap { node in
                guard case let .value(id) = node, id.number >= 0 else { return nil }
                var low = 0, high = values.count
                while low < high {
                    let middle = (low + high) / 2
                    if Int(values[middle]) < id.number { low = middle + 1 } else { high = middle }
                }
                return low < values.count && Int(values[low]) == id.number ? low : nil
            }
            .sorted()
        case let .few(nodes): return nodes.indices.filter { wanted.contains(nodes[$0]) }
        }
    }
}

extension DataFile {
    /// Whether the file can be shown as a tree.
    public var hasTree: Bool { kind != .csv }

    /// The outermost value.
    var root: TreeNode { .value(ValueID(number: 0)) }

    func node(of row: RowID) -> TreeNode? {
        if row.isAdded { return .addedRow(row) }
        guard case let .json(_, tables) = content else { return nil }
        return .value(ValueID(number: Int(tables[row.table].rows[row.number])))
    }

    fileprivate func exactRow(_ id: ValueID) -> RowID? {
        guard id.number >= 0, let row = row(of: id), node(of: row) == .value(id) else { return nil }
        return row
    }

    fileprivate func isList(_ id: ValueID) -> Bool {
        if case let .json(index, _) = content, id.number >= 0 { index.kind(id.number, in: text) == .array } else { false }
    }

    fileprivate func table(ofList id: ValueID) -> Int? {
        if case let .json(_, tables) = content { tables.firstIndex { $0.list == id.number } } else { nil }
    }

    fileprivate func jsonName(ofColumn column: Int, table: Int) -> String? {
        if case let .json(_, tables) = content { tables[table].columns[column].name } else { nil }
    }

    /// The values around a value, from the outermost one inwards.
    func ancestors(of node: TreeNode) -> [TreeNode] {
        guard case let .json(index, tables) = content, let first = tables.first else {
            if case let .value(id) = node { return ancestors(of: id.number) }
            return []
        }
        switch node {
        case let .addedCell(row, _): return ancestors(of: .addedRow(row)) + [.addedRow(row)]
        case .addedRow: return ancestors(of: first.list) + [.value(ValueID(number: first.list))]
        case let .value(id):
            guard let place = missingPlace(id) else { return ancestors(of: id.number) }
            let row = Int(tables[place.row.table].rows[place.row.number])
            return index.nodes.indices.contains(row) ? ancestors(of: row) + [.value(ValueID(number: row))] : []
        }
    }

    private func ancestors(of number: Int) -> [TreeNode] {
        guard case let .json(index, tables) = content else { return [] }
        var ancestors: [TreeNode] = [], current = 0
        while current != number {
            ancestors.append(.value(ValueID(number: current)))
            // A long list of rows is searched by halves.
            if tables.contains(where: { $0.list == current }), let row = row(of: ValueID(number: number)), case let .value(id)? = node(of: row) {
                current = id.number
            } else if let next = index.children(current).first(where: { $0 <= number && number < Int(index.nodes[$0].next) }) {
                current = next
            } else { return ancestors }
        }
        return ancestors
    }

    /// The way to a value, such as `window.size[2]`, from its row if it is in one. Items count from 1, like rows.
    func path(of id: ValueID) -> String? {
        guard case let .json(index, _) = content, id.number >= 0 else { return nil }
        let row = row(of: id).flatMap(node)
        var way = ancestors(of: id.number).compactMap { if case let .value(id) = $0 { id.number } else { nil } } + [id.number]
        if case let .value(row)? = row, let start = way.firstIndex(of: row.number) { way.removeFirst(start) }
        var path = ""
        for (parent, value) in zip(way, way.dropFirst()) {
            if index.nodes[value].key != JSONNode.noKey {
                path += (path.isEmpty ? "" : ".") + (index.key(value, in: text) ?? "")
            } else {
                path += "[\((index.children(parent).enumerated().first { $0.element == value }?.offset ?? 0) + 1)]"
            }
        }
        return path.isEmpty ? nil : path
    }
}

public extension EditedFile {
    /// A row in the tree. Nil for a CSV file.
    func node(of row: RowID) -> TreeNode? { original.node(of: row) }

    /// A cell in the tree. Nil if a JSON row does not have this name.
    func node(_ row: RowID, column: Int) -> TreeNode? {
        guard original.hasTree, type(row, column: column) != .missing else { return nil }
        return row.isAdded ? .addedCell(row, column: column) : .value(original.cell(row, column: column))
    }

    /// The row of a table that a value is in, or is.
    func row(around node: TreeNode) -> RowID? {
        switch node {
        case let .value(id): original.row(of: id)
        case let .addedRow(row), let .addedCell(row, _): row
        }
    }
}
