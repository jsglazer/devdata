@testable import DevDataCore
@testable import DevDataSQL
import DevDataSQLChanges
import Foundation
import Testing

/// Runs an UPDATE or DELETE and checks that the preview, the applied changes, the saved bytes and undo agree.
private func change(_ sql: String, _ text: String, _ kind: DataFile.Kind = .csv,
                    naIsText: Bool = false) throws -> (text: String, items: [ChangeList.Item], found: Int)
{
    var session = try EditSession(file(text, kind))
    let before = session.current
    guard case let .changes(proposal, _) = try SQLStatement.run(sql, on: session.snapshot, naIsText: naIsText, memory: .unlimited) else {
        Issue.record("Not a change: \(sql)"); return ("", [], 0)
    }
    #expect(!session.isDirty, "A preview changes nothing")
    let items = (0 ..< proposal.list.count).map { proposal.list[$0] }
    let isApplied = session.apply(proposal)
    #expect(isApplied)
    #expect(session.isDirty == !items.isEmpty && session.canUndo == !items.isEmpty)
    let applied = ChangeList(from: before, to: session.current)
    #expect((0 ..< applied.count).map { applied[$0] } == items)
    let saved = try session.current.composed().bytes
    let record = try PropertyListDecoder().decode(EditSession.Record.self, from: PropertyListEncoder().encode(session.record))
    #expect(try EditSession(bytes: Array(text.utf8), record: record, memory: .unlimited).current.composed().bytes == saved, "After a crash")
    if session.canUndo { session.undo() }
    #expect(!session.canUndo && !session.isDirty, "One step")
    #expect(try session.current.composed().bytes == Array(text.utf8))
    session.redo()
    #expect(try session.current.composed().bytes == saved)
    return (DevDataSQLTests.text(saved), items, proposal.matchedRows)
}

struct ChangeTests {
    private let csv = "id,v,note\r\n1,10,a\r\n2,9,\"b\"\r\n3,NA,c\r\n4,0.50,\r\n"

    @Test func updatesOnlyTheNamedCells() throws {
        let new = try change("UPDATE data SET v = v * 2 WHERE v > 9", csv)
        #expect(new.text == "id,v,note\r\n1,20,a\r\n2,9,\"b\"\r\n3,NA,c\r\n4,0.50,\r\n" && new.found == 1)
        #expect(new.items == [.init(kind: .changed, row: 1, column: "v", old: "10", new: "20")])
        #expect(try change("UPDATE data SET note = 'x, y', v = id WHERE id = 2", csv).text.contains("2,2,\"x, y\"\r\n"))
        #expect(try change("UPDATE data SET v = 1.10 WHERE id = 1", csv).text.contains("1,1.10,a"), "A number is written as it was typed")
        #expect(try change("UPDATE data SET note = v", csv).text == "id,v,note\r\n1,10,10\r\n2,9,\"9\"\r\n3,NA,\r\n4,0.50,0.50\r\n", "Copies keep their digits")
        #expect(try change("UPDATE data SET v = coalesce(v, 0)", csv).text == csv.replacing("NA", with: "0"))
        #expect(try change("UPDATE data SET id = '0' || id WHERE id = 4", "id\n04\n4\n").text == "id\n004\n04\n")
        #expect(try change("UPDATE data SET v = (SELECT max(d.v) FROM data d), note = v", csv).text.hasPrefix("id,v,note\r\n1,10,10\r\n2,10,\"9\""))
        #expect(try change("UPDATE data SET v = t.id FROM (SELECT id FROM data) t WHERE t.id = data.id AND data.id = 3", csv).text == csv.replacing(
            "NA",
            with: "3",
        ))
    }

    @Test func aChangeThatFindsNothingOrChangesNothing() throws {
        let none = try change("UPDATE data SET v = 1 WHERE id = 99", csv)
        #expect(none.text == csv && none.items.isEmpty && none.found == 0)
        let same = try change("UPDATE data SET v = v, note = note", csv)
        #expect(same.text == csv && same.items.isEmpty && same.found == 4, "NA and blanks stay as they are")
        #expect(try change("UPDATE data SET v = NULL", csv).text == "id,v,note\r\n1,,a\r\n2,,\"b\"\r\n3,NA,c\r\n4,,\r\n")
        #expect(try change("UPDATE data SET v = NULL", csv, naIsText: true).text.contains("3,,c"))
    }

    @Test func deletesRows() throws {
        #expect(try change("DELETE FROM data WHERE v > 0", csv).text == "id,v,note\r\n3,NA,c\r\n", "A missing value is not greater than 0")
        #expect(try change("DELETE FROM data WHERE coalesce(v, 0) > 9", csv).text == csv.replacing("1,10,a\r\n", with: ""))
        let all = try change("DELETE FROM data", csv)
        #expect(all.text == "id,v,note\r\n" && all.found == 4 && all.items.count == 4)
        #expect(all.items.first == .init(kind: .deleted, row: 1, column: nil, old: "1 · 10 · a", new: nil))
    }

    /// The changes of the preview are the ones that are made. A second run would give other numbers.
    @Test func randomNumbersAreThoseOfThePreview() throws {
        let new = try change("UPDATE data SET v = random()", csv)
        #expect(new.items.count == 4)
        for item in new.items { #expect(try new.text.contains(#require(item.new))) }
    }

    @Test func aPreviewOfAnOlderStateIsNotApplied() throws {
        var session = try EditSession(file(csv))
        guard case let .changes(proposal, _) = try SQLStatement.run("DELETE FROM data", on: session.snapshot, naIsText: false, memory: .unlimited)
        else { return }
        try session.set(session.current.row(at: 0), column: 0, to: "5")
        let isTooLate = !session.apply(proposal)
        #expect(isTooLate && session.current.rowCount == 4)
        session.undo()
        let isApplied = session.apply(proposal)
        #expect(isApplied && session.current.rowCount == 0)
    }

    @Test func resultsThatNoFileCanHoldAreRefused() throws {
        let latin = try EditSession(DataFile(bytes: TextEncoding.latin1.encode("a,é\n1,2\n").get(), options: .init(kind: .csv, encoding: .latin1)))
        #expect(message { try SQLStatement.run("UPDATE data SET a = '€'", on: latin.snapshot, naIsText: false, memory: .unlimited) }
            .contains("Row 1, column “a”: “€”"))
        #expect(message { try change("UPDATE data SET v = 1e308 * 10 * id", csv) }.contains("infinite"))
        #expect(message { try change("UPDATE data SET v = CAST(id AS BLOB)", csv) }.contains("not a text"))
        #expect(message { try change("UPDATE data SET v = char(0) || 'x'", csv) }.contains("not a text"))
    }

    @Test func worksOnAddedAndEditedRows() throws {
        var session = try EditSession(file("a,b\n1,x\n2,y\n"))
        let row = try session.addRow(after: session.current.row(at: 0))
        try session.set(row, column: 0, to: "7")
        for sql in ["UPDATE data SET b = a * 2 WHERE a > 1", "DELETE FROM data WHERE b = 14"] {
            guard case let .changes(proposal, _) = try SQLStatement.run(sql, on: session.snapshot, naIsText: false, memory: .unlimited) else { return }
            let isApplied = session.apply(proposal)
            #expect(isApplied)
        }
        #expect(try session.current.composed().bytes == Array("a,b\n1,x\n2,4\n".utf8))
        session.undo()
        #expect(try session.current.composed().bytes == Array("a,b\n1,x\n7,14\n2,4\n".utf8))
    }
}

struct JSONChangeTests {
    @Test(arguments: [
        // A number stays a number and text stays text.
        ("n = n + 1", #"{"n": 2, "t": "5", "b": true, "z": null}"#, [nil] as [String?]),
        ("t = 6", #"{"n": 1, "t": "6", "b": true, "z": null}"#, [nil]),
        ("n = t", #"{"n": 5, "t": "5", "b": true, "z": null}"#, [nil]),
        ("b = false", #"{"n": 1, "t": "5", "b": false, "z": null}"#, [nil]),
        // Every other type is flagged.
        ("n = 'x'", #"{"n": "x", "t": "5", "b": true, "z": null}"#, ["number → text"]),
        ("n = '007'", #"{"n": "007", "t": "5", "b": true, "z": null}"#, ["number → text"]),
        ("b = 1", #"{"n": 1, "t": "5", "b": 1, "z": null}"#, ["true/false → number"]),
        ("n = NULL, t = NULL", #"{"n": null, "t": null, "b": true, "z": null}"#, ["number → null", "text → null"]),
        ("z = 1.50", #"{"n": 1, "t": "5", "b": true, "z": 1.50}"#, ["null → number"]),
        ("z = 'null'", #"{"n": 1, "t": "5", "b": true, "z": "null"}"#, ["null → text"]),
        ("z = NULL", #"{"n": 1, "t": "5", "b": true, "z": null}"#, []),
        ("t = 'a \"b\"' || char(10)", #"{"n": 1, "t": "a \"b\"\n", "b": true, "z": null}"#, [nil]),
    ])
    func typesAreKeptOrFlagged(set: String, expected: String, notes: [String?]) throws {
        let new = try change("UPDATE data SET \(set)", #"[{"n": 1, "t": "5", "b": true, "z": null}]"#, .json)
        #expect(new.text == "[\(expected)]")
        #expect(new.items.map(\.note) == notes)
    }

    @Test func aFilledInValueGetsTheTypeOfItsColumn() throws {
        let text = #"[{"zip": "01234", "n": 1.0, "b": false, "m": 1}, {"zip": null, "n": null, "b": null, "m": "x"}, {"zip": "9"}]"#
        let new = try change("UPDATE data SET zip = coalesce(zip, 5), n = coalesce(n, 0), b = coalesce(b, 'true'), m = coalesce(m, 7)", text, .json)
        #expect(new
            .text == #"[{"zip": "01234", "n": 1.0, "b": false, "m": 1}, {"zip": "5", "n": 0, "b": true, "m": "x"}, {"zip": "9", "n": 0, "b": true, "m": 7}]"#)
        #expect(new.items.map(\.note) == ["null → text", "null → number", "null → true/false", "missing → number", "missing → true/false", "missing → number"])
        #expect(new.items.last?.old == nil && new.items.first?.old == "null")
    }

    /// NULL on a missing name leaves it missing, and on a null leaves it null.
    @Test func worksOnAddedJSONRows() throws {
        var session = try EditSession(file(#"[{"a": 1, "b": "x"}, {"a": 2, "b": "y"}]"#, .json))
        let row = try session.addRow(after: session.current.row(at: 1))
        for (sql, expected) in [
            ("UPDATE data SET a = 5, b = 6 WHERE a IS NULL", #"{"a": 5, "b": "6"}"#), ("UPDATE data SET a = NULL WHERE a = 5", #"{"a": null, "b": "6"}"#),
        ] {
            guard case let .changes(new, _) = try SQLStatement.run(sql, on: session.snapshot, naIsText: false, memory: .unlimited) else { return }
            #expect(new.matchedRows == 1 && session.apply(new))
            #expect(try text(session.current.composed().bytes) == #"[{"a": 1, "b": "x"}, {"a": 2, "b": "y"}, "# + expected + "]")
        }
        session.undo()
        #expect(session.current.text(row, column: 0) == "5")
    }

    @Test func nullAndMissingStayApart() throws {
        let text = "[\n  {\"a\": 1, \"b\": 2}, // one\n  {\"a\": null}, // two\n  {},\n  {\n    \"x\": 1, // last\n  },\n]\n"
        let new = try change("UPDATE data SET b = NULL, a = NULL", text, .jsonc)
        #expect(new.text == text.replacing(#""a": 1, "b": 2"#, with: #""a": null, "b": null"#) && new.found == 4)
        let filled = try change("UPDATE data SET b = 3, a = 4 WHERE a IS NULL", text, .jsonc)
        let expected = "[\n  {\"a\": 1, \"b\": 2}, // one\n  {\"a\": 4, \"b\": 3}, // two\n  {\"a\": 4, \"b\": 3},\n"
            + "  {\n    \"x\": 1,\n    \"a\": 4,\n    \"b\": 3, // last\n  },\n]\n"
        #expect(filled.text == expected)
    }

    @Test func namesAreFoundHoweverTheyAreSpelled() throws {
        let text = #"[{"ab": 1, "a": 2}, {"\u0061": 3, "\u0061b": 4}, {"abc\"": 5, "ab": 6}]"#
        #expect(try select("SELECT a, ab FROM data", file(text, .json)) == [["2", "1"], ["3", "4"], [nil, "6"]])
        #expect(try change("UPDATE data SET a = 9 WHERE ab = 4", text, .json).text == text.replacing("3,", with: "9,"))
    }

    @Test func objectsAndSecondNamesAreRefused() throws {
        #expect(message { try change("UPDATE data SET o = 1", #"[{"o": [1, 2]}]"#, .json) }.contains("Row 1, column “o”"))
        #expect(message { try change("UPDATE data SET \"a (2)\" = 1", #"[{"a": 1, "a": 2}, {"a": 3}]"#, .json) }.contains("Row 2"))
        #expect(try change("UPDATE data SET o = o", #"[{"o": [1, 2]}]"#, .json).items.isEmpty)
    }

    @Test func changesAnyListOfTheFile() throws {
        let text = #"{"a": [{"x": 1}, {"x": 2}], "b": [{"y": 1}, {"y": 2}, {}], "c": 3}"#
        let new = try change("UPDATE b SET y = y + 10 WHERE y IN (SELECT x FROM a WHERE x > 1)", text, .json)
        #expect(new.text == text.replacing(#""y": 2"#, with: #""y": 12"#))
        #expect(new.items == [.init(kind: .changed, row: 2, column: "y", old: "2", new: "12", table: "b")])
        #expect(try change("UPDATE b SET y = 9 WHERE y IS NULL", text, .json).text == text.replacing("{}", with: #"{"y": 9}"#))
        let gone = try change("DELETE FROM b WHERE y = 1", text, .json)
        #expect(gone.text == #"{"a": [{"x": 1}, {"x": 2}], "b": [{"y": 2}, {}], "c": 3}"#)
        #expect(gone.items == [.init(kind: .deleted, row: 1, column: nil, old: "1", new: nil, table: "b")])
        #expect(try change("DELETE FROM a", text, .json).text == #"{"a": [], "b": [{"y": 1}, {"y": 2}, {}], "c": 3}"#)
    }

    @Test(arguments: [
        ("[{\"a\": 1}, {\"a\": 2}, {\"a\": 3}]", "1", "[{\"a\": 2}, {\"a\": 3}]"),
        ("[{\"a\": 1}, {\"a\": 2}, {\"a\": 3}]", "2", "[{\"a\": 1}, {\"a\": 3}]"),
        ("[{\"a\": 1}, {\"a\": 2}, {\"a\": 3}]", "2, 3", "[{\"a\": 1}]"),
        ("[\n  {\"a\": 1},\n  {\"a\": 2},\n  {\"a\": 3}\n]", "3", "[\n  {\"a\": 1},\n  {\"a\": 2}\n]"),
        ("[\r\n  {\"a\": 1},\r\n  {\"a\": 2}\r\n]", "1", "[\r\n  {\"a\": 2}\r\n]"),
        ("[{\n  \"a\": 1\n}, {\n  \"a\": 2\n}]", "1", "[{\n  \"a\": 2\n}]"),
        // Comments: on the same line and directly above go, all others stay.
        (
            "[\n  // list\n\n  // one\n  {\"a\": 1}, // 1\n  // two\n  /* 2 */ {\"a\": 2} /* x */, // y\n\n  // end\n]",
            "2",
            "[\n  // list\n\n  // one\n  {\"a\": 1}, // 1\n\n  // end\n]"
        ),
        ("[\n  // list\n\n  // one\n  // more\n  {\"a\": 1}, // 1\n  {\"a\": 2},\n]", "1", "[\n  // list\n\n  {\"a\": 2},\n]"),
        ("[\n  {\"a\": 1},\n  {\"a\": 2},\n]", "2", "[\n  {\"a\": 1},\n]"),
        ("[ // list\n  {\"a\": 1}, /* 2 */ {\"a\": 2}, // 2b\n]", "2", "[ // list\n  {\"a\": 1},\n]"),
        ("[\n  {\"a\": 1}\n  // free\n  , {\"a\": 2}\n]", "1", "[\n  // free\n   {\"a\": 2}\n]"),
        ("[\n  {\"a\": 1}, // note\n  {\"a\": 2}]", "2", "[\n  {\"a\": 1} // note\n  ]"),
    ])
    func deletedRowsTakeTheirCommentsAndCommasAlong(text: String, rows: String, expected: String) throws {
        // The comma after a kept last row goes too, unless the list had one at its end.
        let new = try change("DELETE FROM data WHERE a IN (\(rows))", text, .jsonc).text
        #expect(new == expected, "\(new)")
    }

    @Test func thePreviewShowsCommentsThatGo() throws {
        let new = try change("DELETE FROM data WHERE a = 1", "[\n  // about one\n  {\"a\": 1}, // more\n  {\"a\": 2}\n]", .jsonc)
        #expect(new.items.map(\.note) == ["With comment: // about one // more"])
    }
}

/// A generated JSONC list where it is known which comment belongs to which row.
private struct GeneratedList {
    var random: SplitMix
    private(set) var count = 0
    private(set) var text = "["
    /// Comments that belong to no row.
    private(set) var kept: [String] = []
    private(set) var owned: [Int: [String]] = [:]
    private var serial = 0

    mutating func chance(_ of: Int) -> Bool { Int.random(in: 0 ..< of, using: &random) == 0 }

    private mutating func comment(_ row: Int?, line: Bool) -> String {
        serial += 1
        if let row { owned[row, default: []].append("c\(serial).") } else { kept.append("c\(serial).") }
        return line ? "// c\(serial)." : "/* c\(serial). */"
    }

    init(seed: UInt64) {
        random = SplitMix(state: seed)
        count = Int.random(in: 1 ... 6, using: &random)
        let ending = chance(3) ? "\r\n" : "\n"
        for row in 0 ..< count {
            let startsLine = row == 0 ? !chance(3) : text.hasSuffix(ending) || !chance(3)
            if startsLine { startLine(row, ending) }
            if chance(5) { text += comment(row, line: false) + " " }
            text += chance(3) ? "{\(ending)    \"i\": \(row) // inside\(row)\(ending)  }" : "{\"i\": \(row)}"
            if chance(6) { text += " " + comment(row, line: false) }
            endRow(row, ending)
        }
        if chance(3) { text += ending + ending + "  " + comment(nil, line: true) + ending }
        text += "]"
    }

    private mutating func startLine(_ row: Int, _ ending: String) {
        if !text.hasSuffix(ending) { text += ending }
        if chance(4) { text += "  " + comment(nil, line: !chance(3)) + ending + ending }
        while chance(3) { text += "  " + comment(row, line: chance(2)) + ending }
        text += "  "
    }

    private mutating func endRow(_ row: Int, _ ending: String) {
        let isLast = row == count - 1
        if !isLast || chance(3) { text += "," }
        guard isLast || chance(2) else { text += " "; return }
        if chance(3) { text += " " + comment(row, line: true) + ending } else if chance(2) { text += ending }
    }
}

struct RandomRemovalTests {
    @Test(arguments: 0 ..< 40) func onlyDeletedRowsAndTheirCommentsGo(group: Int) throws {
        for number in 0 ..< 50 { try run(seed: UInt64(group * 1000 + number)) }
    }

    private func run(seed: UInt64) throws {
        var list = GeneratedList(seed: seed)
        let text = list.text, count = list.count
        let gone = (0 ..< count).filter { _ in list.chance(2) }
        var session = try EditSession(file(text, .jsonc))
        session.deleteRows(gone.map(session.current.row(at:)))
        let result = try session.current.composed(), out = DevDataSQLTests.text(result.bytes)
        let rows = (0 ..< count).filter { !gone.contains($0) }
        #expect((0 ..< result.rowCount).map { result.string(ValueID(number: 2 + $0 * 2)) } == rows.map(String.init), "\(text)")
        for row in 0 ..< count {
            for name in list.owned[row] ?? [] { #expect(out.contains(name) == rows.contains(row), "Seed \(seed): \(name) of row \(row)\n\(text)\n->\n\(out)") }
        }
        for name in list.kept { #expect(out.contains(name), "Seed \(seed): \(name)\n\(text)\n->\n\(out)") }
        session.undo()
        #expect(try session.current.composed().bytes == Array(text.utf8))
    }
}

/// New rows among deleted ones and comments of every kind.
struct RandomAddingTests {
    private struct Row { let id: RowID; let value: Int }

    /// Without comments and white space.
    private static func bare(_ text: String) -> String { text.replacing(/\/\*.*?\*\/|\/\/[^\r\n]*/, with: "").replacing(/\s/, with: "") }

    @Test(arguments: 0 ..< 40) func newRowsMoveNoCommentAndFitTheList(group: Int) throws {
        for number in 0 ..< 60 { try run(seed: UInt64(group * 1000 + number)) }
    }

    private func run(seed: UInt64) throws {
        var list = GeneratedList(seed: seed)
        let text = list.text, count = list.count
        let original = try file(text, .jsonc)
        let hasCommaAtEnd = Self.bare(text).hasSuffix(",]")
        var session = EditSession(original)
        var rows = (0 ..< count).map { Row(id: session.current.row(at: $0), value: $0) }
        for number in 0 ..< Int.random(in: 1 ... 6, using: &list.random) {
            if !rows.isEmpty, list.chance(2) {
                session.deleteRows([rows.remove(at: Int.random(in: 0 ..< rows.count, using: &list.random)).id])
            } else {
                let position = Int.random(in: 0 ... rows.count, using: &list.random)
                let id = try session.addRow(after: position == 0 ? nil : rows[position - 1].id)
                try session.set(id, column: 0, to: String(100 + number))
                rows.insert(Row(id: id, value: 100 + number), at: position)
            }
        }
        #expect((0 ..< session.current.rowCount).map(session.current.row(at:)) == rows.map(\.id))
        let result = try session.current.composed(), out = DevDataSQLTests.text(result.bytes), seen: Comment = "Seed \(seed)\n\(text)\n->\n\(out)"
        #expect((0 ..< result.rowCount).map { result.preview(row: $0, column: 0) } == rows.map { String($0.value) }, seen)
        #expect((0 ..< result.rowCount).allSatisfy { result.value(row: $0, column: 0).map(result.type) == .number }, seen)
        for (position, row) in rows.enumerated() {
            let now = Set(result.comments(of: RowID(original: position)))
            if let before = row.id.original { #expect(now.isSuperset(of: original.comments(of: RowID(original: before))), seen) }
        }
        for name in list.kept { #expect(out.contains(name), seen) }
        if !rows.isEmpty {
            let bare = Self.bare(out)
            #expect(bare.hasSuffix(",]") == hasCommaAtEnd && !bare.contains(",,") && !bare.contains("[,"), seen)
        }
        let copy = try PropertyListDecoder().decode(EditSession.Record.self, from: PropertyListEncoder().encode(session.record))
        #expect(try EditSession(bytes: Array(text.utf8), record: copy, memory: .unlimited).current.composed().bytes == result.bytes)
        while session.canUndo { session.undo() }
        #expect(try session.current.composed().bytes == Array(text.utf8))
    }
}

private struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
