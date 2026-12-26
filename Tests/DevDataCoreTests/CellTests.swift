@testable import DevDataCore
import Foundation
import Testing

/// Copying, pasting, emptying and filling many cells at once.
struct CellTests {
    private func session(_ text: String, _ kind: DataFile.Kind = .csv) throws -> EditSession { try EditSession(open(text, kind)) }
    private func text(_ session: EditSession) throws -> String { try String(validating: session.current.composed().bytes, as: UTF8.self) ?? "invalid" }
    private func rows(_ session: EditSession, _ range: Range<Int>) -> [RowID] { range.map(session.current.row) }

    @Test func aCopyComesBackExactly() throws {
        let values = ["a", "", "\"q\"", "x\"y", "tab\there", "line\nbreak", "\r\n", " space ", "\"", "\"\"", "\"\u{301}", "é"]
        for columns in 1 ... 4 {
            var session = try session("a,b,c,d\n,,,\n,,,\n,,,\n")
            let cells = rows(session, 0 ..< 3)
            try session.setCells(of: cells, columns: 0 ..< columns) { values[($0 * columns + $1) % values.count] }
            let expected = (0 ..< 3).map { row in (0 ..< columns).map { values[(row * columns + $0) % values.count] } }
            #expect(CellText.cells(in: CellText.exact(cells, columns: 0 ..< columns, of: session.current), isExact: true) == expected)
            #expect(CellText.cells(in: CellText.plain(cells, columns: 0 ..< columns, of: session.current), isExact: false) == expected)
        }
    }

    @Test func oneCellIsCopiedAsItsPlainText() throws {
        let session = try session("a,b\n\"two\nlines\",\"\"\"q\"\"\"\n")
        #expect(CellText.plain(rows(session, 0 ..< 1), columns: 0 ..< 1, of: session.current) == "two\nlines")
        #expect(CellText.plain(rows(session, 0 ..< 1), columns: 0 ..< 2, of: session.current) == "\"two\nlines\"\t\"\"\"q\"\"\"")
    }

    @Test(arguments: [
        ("a\tb\r\nc\td\r\n", [["a", "b"], ["c", "d"]]), ("a\rb\r", [["a"], ["b"]]), ("a\n\nb", [["a"], [""], ["b"]]), ("a\t", [["a", ""]]),
        ("\"a\tb\"\tc", [["a\tb", "c"]]), ("\"Hi\" he said\tx", [["\"Hi\" he said", "x"]]), ("\"open\tx\ny", [["\"open", "x"], ["y"]]), ("\"", [["\""]]),
        ("\"\"", [[""]]), ("\"a\"\"", [["\"a\"\""]]), ("", [[""]]),
    ]) func textFromOtherProgramsIsRead(text: String, expected: [[String]]) {
        #expect(CellText.cells(in: text, isExact: false) == expected)
    }

    @Test func eachChangeIsOneStepAndKeepsOtherBytes() throws {
        let file = "a,b,c\r\n1,\"x\", 3\r\n2,y,\"4\"\r\n3,z,5"
        var session = try session(file)
        try session.clearCells(of: rows(session, 0 ..< 2), columns: 1 ..< 3)
        #expect(try text(session) == "a,b,c\r\n1,\"\",\r\n2,,\"\"\r\n3,z,5")
        session.undo()
        #expect(try text(session) == file && !session.isDirty)
        try session.fillDown(from: session.current.row(at: 0), to: rows(session, 1 ..< 3), columns: 0 ..< 2)
        #expect(try text(session) == "a,b,c\r\n1,\"x\", 3\r\n1,x,\"4\"\r\n1,x,5")
        session.undo()
        try session.fillRight(from: 0, to: 1 ..< 3, of: rows(session, 1 ..< 3))
        #expect(try text(session) == "a,b,c\r\n1,\"x\", 3\r\n2,2,\"2\"\r\n3,3,3")
        session.undo()
        session.redo()
        #expect(session.current.text(session.current.row(at: 2), column: 2) == "3")
        session.undo()
        try session.clearCells(of: [], columns: 0 ..< 3)
        #expect(!session.canUndo && !session.isDirty, "Nothing changed, so there is no step")
    }

    @Test func addedRowsAndColumnsTakePart() throws {
        var session = try session("a,b\n1,2\n3,4\n")
        _ = try session.addRow(after: session.current.row(at: 0))
        try session.insertColumn(named: "n", at: 1)
        try session.fillDown(from: session.current.row(at: 0), to: rows(session, 1 ..< 3), columns: 0 ..< 3)
        try session.fillRight(from: 0, to: 1 ..< 2, of: rows(session, 0 ..< 3))
        #expect(try text(session) == "a,n,b\n1,1,2\n1,1,2\n1,1,2\n")
        try session.clearCells(of: rows(session, 1 ..< 2), columns: 0 ..< 3)
        #expect(try text(session) == "a,n,b\n1,1,2\n,,\n1,1,2\n")
    }

    @Test func oneRefusedCellChangesNothing() throws {
        var json = try session(#"[{"n": 1}, {"n": 2}, {"n": {}}]"#, .json)
        #expect(throws: CellsProblem(row: RowID(original: 1), column: 0, problem: .notANumber("x"))) {
            try json.setCells(of: rows(json, 0 ..< 2), columns: 0 ..< 1) { row, _ in ["5", "x"][row] }
        }
        #expect(throws: CellsProblem(row: RowID(original: 2), column: 0, problem: .isContainer)) {
            try json.clearCells(of: rows(json, 0 ..< 3), columns: 0 ..< 1)
        }
        #expect(throws: CellsProblem(row: RowID(original: 2), column: 0, problem: .isContainer)) {
            try json.fillDown(from: json.current.row(at: 2), to: rows(json, 0 ..< 2), columns: 0 ..< 1)
        }
        #expect(!json.isDirty && !json.canUndo)
        var latin = try EditSession(open(TextEncoding.latin1.encode("é,b\n1,2\n").get(), .csv, .latin1))
        #expect(throws: CellsProblem.self) { try latin.setCells(of: rows(latin, 0 ..< 1), columns: 0 ..< 2) { _, column in ["ok", "→"][column] } }
        #expect(!latin.isDirty)
    }

    @Test func emptiedJSONValuesBecomeNullAndKeepTheirType() throws {
        let file = #"[{"n": 1, "t": "x", "b": true, "z": null}, {"n": 2}]"#
        var session = try session(file, .json)
        let all = rows(session, 0 ..< 2)
        try session.clearCells(of: all, columns: 0 ..< 4)
        #expect(try text(session) == #"[{"n": null, "t": null, "b": null, "z": null}, {"n": null}]"#)
        // What is typed there later is again a text, a number, or true or false.
        #expect(throws: EditProblem.notANumber("x")) { try session.set(all[0], column: 0, to: "x") }
        try session.set(all[0], column: 0, to: "7")
        try session.set(all[0], column: 1, to: "007")
        try session.set(#require(session.current.node(all[0], column: 2)), to: "false")
        #expect(try text(session) == #"[{"n": 7, "t": "007", "b": false, "z": null}, {"n": null}]"#)
        for _ in 0 ..< 4 { session.undo() }
        #expect(try text(session) == file && !session.isDirty)
        // A name that was not there goes away again.
        try session.set(all[1], column: 1, to: "y")
        try session.clearCells(of: [all[1]], columns: 1 ..< 4)
        #expect(try text(session) == file)
    }

    @Test func pastedAndFilledJSONValuesGetTheRightType() throws {
        var session = try session(#"[{"t": "a", "n": 1, "m": "5"}, {"t": null, "n": null, "m": 6}, {"m": null}]"#, .json)
        let all = rows(session, 0 ..< 3)
        try session.setCells(of: all, columns: 0 ..< 2) { row, column in [["5", "8"], ["6", "9"], ["7", ""]][row][column] }
        #expect(try text(session) == #"[{"t": "5", "n": 8, "m": "5"}, {"t": "6", "n": 9, "m": 6}, {"m": null, "t": "7"}]"#)
        try session.fillDown(from: all[0], to: [all[2]], columns: 0 ..< 3)
        #expect(try text(session) == #"[{"t": "5", "n": 8, "m": "5"}, {"t": "6", "n": 9, "m": 6}, {"m": "5", "t": "5", "n": 8}]"#)
        // Another program writes a null as a word or as nothing.
        try session.setCells(of: all, columns: 1 ..< 2) { row, _ in ["null", "", "3"][row] }
        #expect(all.map { session.current.text($0, column: 1) } == ["null", "null", "3"])
    }

    @Test func changedCellsSurviveACrash() throws {
        let file = #"[{"n": 1, "t": "x"}, {"n": 2}]"#
        var session = try session(file, .json)
        try session.clearCells(of: rows(session, 0 ..< 1), columns: 0 ..< 2)
        try session.setCells(of: rows(session, 1 ..< 2), columns: 1 ..< 2) { _, _ in "9" }
        let data = try JSONEncoder().encode(session.record)
        let again = try EditSession(bytes: Array(file.utf8), record: JSONDecoder().decode(EditSession.Record.self, from: data), memory: .unlimited)
        #expect(try text(again) == text(session))
    }
}
