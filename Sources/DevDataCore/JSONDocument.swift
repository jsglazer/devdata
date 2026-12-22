/// A JSON text for changing single places. Everything else stays as it is, byte for byte. Used for drawings, which are always UTF-8.
package struct JSONDocument: Sendable {
    package struct Node: Hashable, Sendable { let number: Int }

    /// New text in place of a range.
    package struct Splice: Sendable {
        let range: Range<Int>
        let new: String
    }

    private let text: SourceText
    private let index: JSONIndex

    package init(_ bytes: [UInt8]) throws {
        text = try SourceText(bytes: bytes, encoding: .utf8)
        index = try JSONIndex.read(text, allowsComments: false, memory: .unlimited)
    }

    package var root: Node { Node(number: 0) }
    package func children(_ node: Node) -> [Node] { index.children(node.number).map(Node.init) }
    package func name(_ node: Node) -> String? { index.nodes[node.number].key == JSONNode.noKey ? nil : index.key(node.number, in: text) }
    package func member(_ name: String, of node: Node) -> Node? { children(node).first { self.name($0)?.isSameText(as: name) == true } }

    /// The content of a text. Nil for any other value.
    package func string(_ node: Node) -> String? {
        guard index.kind(node.number, in: text) == .string else { return nil }
        return text.string(index.range(node.number)).flatMap(JSONIndex.unescaped)
    }

    package static func literal(_ text: String) -> String { JSONIndex.literal(text) }

    /// Every text in the file that is not inside `skipped`, with the ID of the innermost object around it.
    package func texts(outside skipped: Node?) -> [(text: String, id: String?)] {
        var found: [(String, String?)] = [], ids: [(end: Int, id: String?)] = [], node = 0
        while node < index.nodes.count {
            while let last = ids.last, last.end <= node { ids.removeLast() }
            if node == skipped?.number { node = Int(index.nodes[node].next); continue }
            if index.kind(node, in: text) == .object {
                let id = member("id", of: Node(number: node)).flatMap(string)
                ids.append((Int(index.nodes[node].next), id ?? ids.last?.id))
            }
            if let string = string(Node(number: node)) { found.append((string, ids.last?.id)) }
            node += 1
        }
        return found
    }

    /// Whether two files have the same bytes before and after one value of the outermost object.
    package func isSame(as other: JSONDocument, outside name: String) -> Bool {
        guard let mine = member(name, of: root), let theirs = other.member(name, of: other.root) else { return false }
        let own = text.byteRange(index.range(mine.number)), its = other.text.byteRange(other.index.range(theirs.number))
        return text.bytes[..<own.lowerBound] == other.text.bytes[..<its.lowerBound] && text.bytes[own.upperBound...]
            .elementsEqual(other.text.bytes[its.upperBound...])
    }

    // MARK: Places

    /// Where a value starts, with its name if it has one.
    private func start(_ node: Node) -> Int {
        let key = index.nodes[node.number].key
        return key == JSONNode.noKey ? index.range(node.number).lowerBound : Int(key)
    }

    private func end(_ node: Node) -> Int { index.range(node.number).upperBound }

    private func isSpace(_ position: Int) -> Bool { [ASCII.space, ASCII.tab, ASCII.lineFeed, ASCII.carriageReturn].contains(text[position]) }

    private func spaces(before position: Int) -> String {
        var start = position
        while start > 0, isSpace(start - 1) { start -= 1 }
        return text.string(start ..< position) ?? ""
    }

    /// The line break and the indentation of the line that a value starts on. Nil if the whole file is one line.
    package func newLine(at node: Node) -> String? {
        var start = index.range(node.number).lowerBound
        while start > 0, text[start - 1] != ASCII.lineFeed { start -= 1 }
        guard start > 0 else { return nil }
        var end = start
        while text[end] == ASCII.space || text[end] == ASCII.tab { end += 1 }
        return (start > 1 && text[start - 2] == ASCII.carriageReturn ? "\r\n" : "\n") + (text.string(start ..< end) ?? "")
    }

    // MARK: Changes

    package func replacing(_ node: Node, with literal: String) -> Splice { Splice(range: index.range(node.number), new: literal) }

    /// Gives a value another name.
    package func renaming(_ node: Node, to name: String) -> Splice {
        let start = start(node), length = index.key(node.number, in: text) == nil ? 0 : keyLength(at: start)
        return Splice(range: start ..< start + length, new: Self.literal(name))
    }

    private func keyLength(at start: Int) -> Int {
        var position = start + 1
        while text[position] != ASCII.quote { position += text[position] == ASCII.backslash ? 2 : 1 }
        return position + 1 - start
    }

    /// Takes a value out of its object or list, with one comma.
    package func removing(_ node: Node, from container: Node) -> Splice {
        let all = children(container)
        guard let place = all.firstIndex(of: node), all.count > 1 else {
            let whole = index.range(container.number)
            return Splice(range: whole.lowerBound + 1 ..< whole.upperBound - 1, new: "")
        }
        return Splice(range: place > 0 ? end(all[place - 1]) ..< end(node) : start(node) ..< start(all[1]), new: "")
    }

    /// Puts a value into an object or list, with the spaces that its neighbour has.
    /// - Parameter next: the value that it comes before. Nil puts it at the end.
    package func inserting(_ new: String, into container: Node, before next: Node?) -> Splice {
        if let next {
            let position = start(next), own = spaces(before: position)
            return Splice(range: position ..< position, new: new + "," + (own.isEmpty ? " " : own))
        }
        guard let last = children(container).last else {
            let whole = index.range(container.number)
            return Splice(range: whole.lowerBound + 1 ..< whole.upperBound - 1, new: new)
        }
        // An object often starts right after its bracket. Between its values there is usually a space.
        let own = spaces(before: start(last))
        return Splice(range: end(last) ..< end(last), new: "," + (own.isEmpty ? " " : own) + new)
    }

    /// The bytes with some places changed. The places must not overlap.
    package func bytes(with splices: [Splice]) -> [UInt8] {
        var out: [UInt8] = [], copied = 0
        for splice in splices.sorted(by: { ($0.range.lowerBound, $0.range.upperBound) < ($1.range.lowerBound, $1.range.upperBound) }) {
            let range = text.byteRange(splice.range)
            out += text.bytes[copied ..< range.lowerBound]
            out += Array(splice.new.utf8)
            copied = range.upperBound
        }
        return out + text.bytes[copied...]
    }
}
