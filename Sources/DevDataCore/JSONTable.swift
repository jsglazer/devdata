/// The rows and columns of a list of objects inside a JSON file. Holds node numbers only.
struct JSONTable: Sendable {
    struct Column: Sendable {
        let name: String
        /// A name that appears twice in one object makes two columns, so no duplicate is hidden.
        let occurrence: Int
        /// Where the name is first written in the file.
        fileprivate let sample: UInt32
        var title: String { occurrence == 0 ? name : "\(name) (\(occurrence + 1))" }
    }

    private struct ColumnKey: Hashable {
        let name: ExactText
        let occurrence: Int
    }

    /// The name of the list in the outermost object. Nil if the list is the whole file.
    let name: String?
    let list: Int
    let rows: [UInt32]
    let columns: [Column]

    /// The outermost list, or else every list of objects directly inside the outermost object. The grid shows the first one.
    static func all(in index: JSONIndex, text: SourceText, memory: MemoryGuard) throws -> [JSONTable] {
        let isInObject = index.kind(0, in: text) == .object
        let candidates = isInObject ? Array(index.children(0)) : [0]
        let lists = candidates.filter { node in
            guard index.kind(node, in: text) == .array, index.nodes[node].next > UInt32(node + 1) else { return false }
            return index.children(node).allSatisfy { index.kind($0, in: text) == .object }
        }
        return try lists.map { try JSONTable(list: $0, name: isInObject ? index.key($0, in: text) : nil, index: index, text: text, memory: memory) }
    }

    private init(list: Int, name: String?, index: JSONIndex, text: SourceText, memory: MemoryGuard) throws {
        self.name = name
        self.list = list
        let count = index.children(list).reduce(0) { count, _ in count + 1 }
        try memory.require(count * MemoryLayout<UInt32>.size)
        var rows: [UInt32] = []
        rows.reserveCapacity(count)
        var columns: [Column] = []
        var known: [ColumnKey: Int] = [:]
        for row in index.children(list) {
            rows.append(UInt32(row))
            if rows.count & 0xFFFF == 0 { try memory.checkpoint() }
            // Nearly every row has the same names in the same order as the columns so far.
            var position = 0
            let isRegular = index.children(row).allSatisfy { value in
                defer { position += 1 }
                return position < columns.count && index.isSameSpelling(index.nodes[value].key, columns[position].sample, in: text)
            }
            if isRegular { continue }
            var seen: [ExactText: Int] = [:]
            for value in index.children(row) {
                let name = index.key(value, in: text) ?? ""
                let exact = ExactText(name)
                let occurrence = seen[exact, default: 0]
                seen[exact] = occurrence + 1
                let key = ColumnKey(name: exact, occurrence: occurrence)
                guard known[key] == nil else { continue }
                known[key] = columns.count
                columns.append(Column(name: name, occurrence: occurrence, sample: index.nodes[value].key))
            }
        }
        self.rows = rows
        self.columns = columns
    }

    /// The node of a cell, or nil if the row's object does not have this name.
    func node(row: Int, column: Int, index: JSONIndex, text: SourceText) -> Int? {
        let wanted = columns[column]
        var occurrence = 0
        for value in index.children(Int(rows[row])) {
            guard index.isSameName(index.nodes[value].key, wanted.sample, in: text) else { continue }
            if occurrence == wanted.occurrence { return value }
            occurrence += 1
        }
        return nil
    }
}
