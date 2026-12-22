@testable import DevDataCore
import Foundation
import Testing

/// Typing over null and missing values, and new rows.
struct JSONEditingTests {
    private func text(_ session: EditSession) throws -> String { try String(validating: session.current.composed().bytes, as: UTF8.self) ?? "invalid" }

    @Test(arguments: [
        // All other values are text, numbers, true or false, different, or null.
        (#""x""#, "5", #""5""#), (#""x""#, "true", #""true""#), ("1", "5", "5"), ("1", "x", #""x""#), ("1", "true", #""true""#), ("true", "false", "false"),
        ("true", "5", "5"), ("null", "0.50", "0.50"), ("null", "007", #""007""#), ("null", "true", "true"), ("null", "", #""""#), ("{}", "5", "5"),
    ])
    func aNullBecomesWhatItsColumnHolds(other: String, typed: String, expected: String) throws {
        for (empty, isMissing) in [(#"{"z": 0, "a": null}"#, false), (#"{"z": 0}"#, true)] {
            var session = try EditSession(open("[{\"z\": 1, \"a\": \(other)}, \(empty)]", .json))
            try session.set(RowID(original: 1), column: 1, to: typed)
            // An empty text leaves a missing name as it is.
            let new = isMissing && typed.isEmpty ? empty : "{\"z\": 0, \"a\": \(expected)}"
            #expect(try text(session) == "[{\"z\": 1, \"a\": \(other)}, \(new)]")
            session.undo()
            #expect(!session.isDirty)
        }
    }

    @Test func aFilledValueCanBeTypedAgainAndEmptied() throws {
        var session = try EditSession(open(#"[{"a": null}, {"b": 1}]"#, .json))
        for typed in ["x", "5", "null"] { try session.set(RowID(original: 0), column: 0, to: typed) }
        #expect(session.current.edits.isEmpty)
        for typed in ["x", "5"] { try session.set(RowID(original: 1), column: 0, to: typed) }
        #expect(try text(session) == #"[{"a": null}, {"b": 1, "a": 5}]"#)
        try session.set(RowID(original: 1), column: 0, to: "")
        #expect(session.current.edits.isEmpty)
        #expect(session.current.text(RowID(original: 1), column: 0) == nil)
    }

    @Test(arguments: [
        ("[\n  {\"a\": 1}, // first\n  // two\n  {\"a\": 2} // last\n]", 0, "[\n  {\"a\": 1}, // first\n  {\"a\": null},\n  // two\n  {\"a\": 2} // last\n]"),
        ("[\n  {\"a\": 1}, // first\n  {\"a\": 2} // last\n]", 1, "[\n  {\"a\": 1}, // first\n  {\"a\": 2}, // last\n  {\"a\": null}\n]"),
        ("[\r\n\t{\"a\":1},\r\n]", 0, "[\r\n\t{\"a\":1},\r\n\t{\"a\":null},\r\n]"),
        ("[{\"a\":1},{\"a\":2}]", 0, "[{\"a\":1},{\"a\":null},{\"a\":2}]"), ("[{\"a\":1}]", 0, "[{\"a\":1},{\"a\":null}]"),
        ("[{\"a\": 1}, {\"a\": 2}]", 1, "[{\"a\": 1}, {\"a\": 2}, {\"a\": null}]"), ("[{\"a\": 1}, {\"a\": 2}]", -1, "[{\"a\": null}, {\"a\": 1}, {\"a\": 2}]"),
        ("[{\"a\": 1} /* one */]", 0, "[{\"a\": 1} /* one */, {\"a\": null}]"),
        ("[{\"a\": 1},\n {\"a\": 2}]", 1, "[{\"a\": 1},\n {\"a\": 2},\n {\"a\": null}]"),
        ("{\"x\": [\n  {\n    \"a\": 1,\n    \"b\": {\"c\": 2}\n  }\n], \"y\": 0}", 0,
         "{\"x\": [\n  {\n    \"a\": 1,\n    \"b\": {\"c\": 2}\n  },\n  {\n    \"a\": null,\n    \"b\": null\n  }\n], \"y\": 0}"),
        ("[\n  {\"a\": 1}\n  // note\n  , {\"a\": 2}\n]", 0, "[\n  {\"a\": 1}\n  // note\n  , {\"a\": null}, {\"a\": 2}\n]"),
    ])
    func aNewRowLooksLikeItsNeighbours(file: String, after: Int, expected: String) throws {
        var session = try EditSession(open(file, .jsonc))
        let row = try session.addRow(after: after < 0 ? nil : session.current.row(at: after))
        #expect(try text(session) == expected)
        #expect(session.current.row(at: after + 1) == row)
        session.undo()
        #expect(try text(session) == file)
    }

    @Test func aNewRowHasTheNamesOfTheRowBefore() throws {
        var session = try EditSession(open(#"[{"a": 1, "a": 2}, {"b": "x"}]"#, .json))
        let row = try session.addRow(after: RowID(original: 1))
        #expect((0 ..< 3).map { session.current.text(row, column: $0) } == [nil, nil, "null"])
        try session.set(row, column: 2, to: "7")
        try session.set(row, column: 0, to: "8")
        #expect(throws: EditProblem.isMissing) { try session.set(row, column: 1, to: "1") }
        #expect(try text(session) == #"[{"a": 1, "a": 2}, {"b": "x"}, {"a": 8, "b": "7"}]"#)
        try session.set(row, column: 0, to: "null")
        #expect(try text(session).hasSuffix(#"{"a": null, "b": "7"}]"#))
        let copy = try PropertyListDecoder().decode(EditSession.Record.self, from: PropertyListEncoder().encode(session.record))
        #expect(try text(EditSession(bytes: session.current.original.bytes, record: copy, memory: .unlimited)) == text(session))
    }

    @Test func aDeletedListCanBeFilledAgain() throws {
        var session = try EditSession(open("[\n  {\"a\": 1},\n  {\"a\": 2}\n]\n", .json))
        session.deleteRows([RowID(original: 0), RowID(original: 1)])
        #expect(try text(session) == "[\n]\n")
        try session.set(session.addRow(after: nil), column: 0, to: "3")
        #expect(try text(session) == "[\n  {\"a\": 3}\n]\n")
    }

    @Test func recordedRowsThatDoNotFitAreRefused() throws {
        let file = try open(#"[{"a": 1}]"#, .json)
        for (text, type) in [("x", ValueType.number), ("x", .null), ("1", .missing), ("1", .field), ("{}", .container)] {
            let row = EditedFile.AddedRow(after: 0, cells: [text], types: [type])
            #expect(throws: RecordProblem.doesNotFit) { try EditedFile(file, repeating: .init(values: [:], deleted: [], added: [row], addedAfter: [0: [-1]])) }
        }
    }

    @Test func changesOutsideRowsNameTheWay() throws {
        var session = try EditSession(open(#"{"w": {"size": [1, null]}, "rows": [{"a": {"b": [true]}}, {"a": null}]}"#, .json))
        let ids = session.current.original.allValues
        for (number, text) in [(4, "5"), (9, "false")] { try session.set(.value(ids[number]), to: text) }
        let list = ChangeList(from: session.saved, to: session.current)
        #expect((0 ..< list.count).map { list[$0] } == [
            .init(kind: .changed, row: nil, column: "w.size[2]", old: "null", new: "5", note: "null → number", isOutsideRows: true),
            .init(kind: .changed, row: 1, column: "a.b[1]", old: "true", new: "false"),
        ])
        #expect(try text(session) == #"{"w": {"size": [1, 5]}, "rows": [{"a": {"b": [false]}}, {"a": null}]}"#)
    }
}

struct TreeTests {
    private func lines(_ tree: JSONTree) -> [String] {
        (0 ..< tree.lineCount).map { number in
            let line = tree[number]
            return String(repeating: " ", count: line.depth) + line.name + "=" + tree.text(line).value
        }
    }

    @Test func listsOnlyWhatIsOpen() throws {
        var tree = try JSONTree(EditedFile(open(#"{"n": 1.50, "list": [1, [2, "x"], {}], "s": "a\nb", "e": null}"#, .json)))
        #expect(lines(tree) == ["=n: 1.50 · s: a b", " n=1.50", " list=3 items", " s=a b", " e=null"])
        tree.setOpen(tree[2].node, true)
        tree.setOpen(tree[4].node, true)
        #expect(lines(tree) == ["=n: 1.50 · s: a b", " n=1.50", " list=3 items", "  1=1", "  2=2 items", "   1=2", "   2=x", "  3=empty", " s=a b", " e=null"])
        #expect((0 ..< 10).map { tree.line(of: tree[$0].node) } == Array(0 ..< 10))
        #expect(tree.parentLine(of: tree[6].node) == 4 && tree[4].isOpen && !tree[7].isOpen)
        tree.setOpen(tree[1].node, true)
        #expect(tree.lineCount == 10, "A simple value has nothing inside")
        // What was open inside is open again.
        tree.setOpen(tree[2].node, false)
        #expect(tree.lineCount == 5)
        tree.setOpen(tree[2].node, true)
        #expect(tree.lineCount == 10)
        tree.setOpen(tree[0].node, false)
        #expect(lines(tree) == ["=n: 1.50 · s: a b"])
    }

    @Test func aSingleValueIsATree() throws {
        var session = try EditSession(open(" 42 ", .json))
        #expect(lines(JSONTree(session.current)) == ["=42"])
        try session.set(JSONTree(session.current)[0].node, to: "43")
        #expect(try session.current.composed().bytes == Array(" 43 ".utf8))
    }

    @Test func showsAddedDeletedFilledAndFilteredRows() throws {
        var session = try EditSession(open(#"[{"a": 1}, {"a": 2, "b": "x"}, {"a": 3}]"#, .json))
        var tree = JSONTree(session.current)
        for line in [3, 1] { tree.setOpen(tree[line].node, true) }
        try session.set(RowID(original: 0), column: 1, to: "new")
        let row = try session.addRow(after: RowID(original: 0))
        session.deleteRows([RowID(original: 1)])
        tree.show(session.current, shown: nil)
        #expect(lines(tree) == ["=3 items", " 1=a: 1 · b: new", "  a=1", "  b=new", " 2=2 names", " 3=a: 3", "  a=3"])
        #expect(tree.reveal(.addedCell(row, column: 0)) == 5)
        #expect(lines(tree)[4 ... 5] == [" 2=2 names", "  a=null"])
        try session.set(tree[5].node, to: "9")
        #expect(session.current.text(row, column: 0) == "9")

        tree.show(session.current, shown: .init(rows: [row, RowID(original: 2)], positions: [1, 2]))
        #expect(lines(tree) == ["=2 of 3 items", " 2=a: 9", "  a=9", "  b=null", " 3=a: 3", "  a=3"])
        #expect(try tree.reveal(#require(session.current.original.node(of: RowID(original: 0)))) == nil, "Hidden by the filter")
        #expect(try tree.reveal(#require(session.current.original.node(of: RowID(original: 1)))) == nil, "Deleted")
        #expect((0 ..< tree.lineCount).map { tree.file.row(of: tree[$0].node) } == [nil, row, nil, nil, RowID(original: 2), nil])
    }

    @Test func undoSaysWhatItChanged() throws {
        var session = try EditSession(open(#"{"o": {"p": [1, 2]}, "rows": [{"a": 1}]}"#, .json))
        let id = TreeNode.value(ValueID(number: 4))
        try session.set(id, to: "5")
        session.undo()
        var tree = JSONTree(session.current)
        #expect(session.lastChanged == id && tree.line(of: id) == nil && tree.reveal(id) == 4)
    }

    /// Random trees and openings, compared with a plain walk through the same values.
    @Test(arguments: 0 ..< 200) func linesMatchAPlainWalk(seed: UInt64) throws {
        var random = Seeded(state: seed &* 977 &+ 3)
        func value(_ depth: Int) -> String {
            let count = Int.random(in: 0 ... 4, using: &random)
            switch Int.random(in: depth > 4 ? 2 ... 3 : 0 ... 3, using: &random) {
            case 0: return "[" + (0 ..< count).map { _ in value(depth + 1) }.joined(separator: ",") + "]"
            case 1: return "{" + (0 ..< count).map { "\"k\($0)\":" + value(depth + 1) }.joined(separator: ",") + "}"
            default: return "\(count)"
            }
        }
        let file = try open("[\((0 ..< 4).map { _ in value(1) }.joined(separator: ","))]", .json)
        guard case let .json(index, _) = file.content else { return }
        var tree = JSONTree(EditedFile(file)), open: Set = [0]
        for _ in 0 ..< 30 {
            let node = Int.random(in: 0 ..< index.nodes.count, using: &random)
            let isContainer = file.type(of: ValueID(number: node)) == .container
            if Bool.random(using: &random) {
                tree.setOpen(.value(ValueID(number: node)), true)
                if isContainer { open.insert(node) }
            } else { tree.setOpen(.value(ValueID(number: node)), false); open.remove(node) }
        }
        var expected: [Int] = []
        func walk(_ node: Int) {
            expected.append(node)
            if open.contains(node) { index.children(node).forEach(walk) }
        }
        walk(0)
        #expect((0 ..< tree.lineCount).map { tree[$0].node } == expected.map { .value(ValueID(number: $0)) })
        #expect(expected.map { tree.line(of: .value(ValueID(number: $0))) } == expected.indices.map(\.self))
    }
}
