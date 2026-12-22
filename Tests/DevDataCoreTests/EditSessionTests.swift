@testable import DevDataCore
import Foundation
import Testing

struct EditSessionTests {
    private func session(_ text: String, _ kind: DataFile.Kind = .csv) throws -> EditSession { try EditSession(open(text, kind)) }
    private func text(_ session: EditSession) throws -> String { try String(validating: session.current.composed().bytes, as: UTF8.self) ?? "invalid" }

    @Test func undoAndRedoWalkThroughTheSteps() throws {
        var session = try session("a,b\n1,x\n2,y\n")
        #expect(!session.isDirty && !session.canUndo && !session.canRedo)
        #expect(try !session.set(session.current.row(at: 0), column: 0, to: "1"), "The same text is no step")
        try session.set(session.current.row(at: 0), column: 0, to: "5")
        try session.deleteRows([session.current.row(at: 1)])
        #expect(try text(session) == "a,b\n5,x\n")
        #expect(session.undo() == RowID(original: 1))
        #expect(try text(session) == "a,b\n5,x\n2,y\n")
        session.undo()
        #expect(!session.isDirty && session.canRedo)
        #expect(session.undo() == nil)
        session.redo()
        #expect(try text(session) == "a,b\n5,x\n2,y\n")
        try session.set(session.current.row(at: 1), column: 1, to: "z")
        #expect(!session.canRedo, "A new change ends the redo steps")
    }

    @Test func aStepAfterUndoingASavedOneIsNotTakenForSaved() throws {
        var session = try session("a\n1\n")
        try session.set(session.current.row(at: 0), column: 0, to: "2")
        session.markSaved(session.snapshot)
        session.undo()
        try session.set(session.current.row(at: 0), column: 0, to: "3")
        #expect(session.isDirty)
    }

    @Test func changesDuringASaveStayUnsaved() throws {
        var session = try session("a\n1\n")
        try session.set(session.current.row(at: 0), column: 0, to: "2")
        let snapshot = session.snapshot
        try session.set(session.current.row(at: 0), column: 0, to: "3")
        session.markSaved(snapshot)
        #expect(session.isDirty)
        session.undo()
        #expect(!session.isDirty)
    }

    @Test(arguments: [
        ("a,b\n1,x\n2,y\n", 0, "a,b\n1,x\n,\n2,y\n"), ("a,b\r\n1,x\r\n2,y", 1, "a,b\r\n1,x\r\n2,y\r\n,"),
        ("a;b\n1;x", -1, "a;b\n;\n1;x"), ("a,b", -1, "a,b\n,"), ("a\n1\n\n\n2\n", 0, "a\n1\n\"\"\n\n\n2\n"), ("a,b\n1,\n", 0, "a,b\n1,\n,\n"),
        ("a,b\n1,", 0, "a,b\n1,\n,"),
    ])
    func anAddedRowGetsTheLineEndingOfTheRowBefore(file: String, after: Int, expected: String) throws {
        var session = try session(file)
        let row = try session.addRow(after: after < 0 ? nil : session.current.row(at: after))
        #expect(try text(session) == expected)
        #expect(session.current.row(at: after + 1) == row)
        session.undo()
        #expect(try text(session) == file)
    }

    @Test(arguments: [
        ("a,b\n1,x\n2,y\n", [0], "a,b\n2,y\n"), ("a,b\r\n1,x\n2,y", [1], "a,b\r\n1,x\n"), ("a,b\n1,x\n2,y", [0, 1], "a,b\n"),
        ("a,b\n\n\"1\n1\",x\n\n2,y\n", [0], "a,b\n\n\n2,y\n"), ("a\r1\n\n2\n", [0], "a\r\n2\n"),
    ])
    func aDeletedRowTakesItsLineEndingAlong(file: String, rows: [Int], expected: String) throws {
        var session = try session(file)
        try session.deleteRows(rows.map(session.current.row(at:)))
        #expect(try text(session) == expected)
        session.undo()
        #expect(try text(session) == file)
    }

    @Test func theLastRowWithoutALineEndingIsReplacedByAddedRows() throws {
        var session = try session("a,b\n1,x\n2,y")
        let first = try session.addRow(after: session.current.row(at: 1))
        _ = try session.addRow(after: first)
        try session.set(first, column: 0, to: "3")
        try session.deleteRows([RowID(original: 1)])
        #expect(try text(session) == "a,b\n1,x\n3,\n,")
        // An empty last field that is edited while a row is added at the same place.
        var other = try self.session("a,b\n1,")
        _ = try other.addRow(after: other.current.row(at: 0))
        try other.set(RowID(original: 0), column: 1, to: "x")
        #expect(try text(other) == "a,b\n1,x\n,")
    }

    @Test func refusedChangesLeaveEverythingAsItWas() throws {
        var latin = try EditSession(open(TextEncoding.latin1.encode("a\né\n").get(), .csv, .latin1))
        let row = try latin.addRow(after: nil)
        #expect(throws: EditProblem.notEncodable(character: "€", encoding: .latin1)) { try latin.set(row, column: 0, to: "5 €") }
        #expect(latin.current.text(row, column: 0)?.isEmpty == true)

        var json = try session(#"[{"a": 1, "b": null}, {"b": "x"}]"#, .json)
        let rows = [json.current.row(at: 0), json.current.row(at: 1)]
        #expect(throws: EditProblem.notANumber("x")) { try json.set(rows[0], column: 0, to: "x") }
        #expect(throws: EditProblem.isNull) { try json.set(rows[0], column: 1, to: "x") }
        #expect(throws: EditProblem.isMissing) { try json.set(rows[1], column: 0, to: "1") }
        #expect(throws: EditProblem.rowsAreFixed) { try json.deleteRows(rows) }
        #expect(throws: EditProblem.rowsAreFixed) { try json.addRow(after: nil) }
        #expect(!json.isDirty && !json.canUndo)
        #expect(rows.map { row in (0 ..< 2).map { json.current.problemEditing(row, column: $0) } } == [[nil, .isNull], [.isMissing, nil]])
        #expect(!json.current.canChangeRows)
    }

    @Test func aRecordForOtherContentIsRefused() throws {
        var long = try session("a,b\n1,x\n2,y\n3,z\n")
        try long.set(RowID(original: 2), column: 1, to: "Q")
        let record = long.record
        #expect(throws: (any Error).self) { try EditSession(bytes: Array("a,b\n1,x\n".utf8), record: record, memory: .unlimited) }
        #expect(throws: (any Error).self) { try EditedFile(open("a\n1\n", .csv), repeating: .init(values: [:], deleted: [5], added: [], addedAfter: [:])) }
        #expect(throws: (any Error).self) {
            try EditedFile(open("a\n1\n", .csv), repeating: .init(values: [:], deleted: [], added: [.init(after: 0, cells: ["x"])], addedAfter: [:]))
        }
    }
}

struct ChangeListTests {
    @Test func listsDifferencesInTheOrderOfTheRows() throws {
        var session = try EditSession(open("a,b\n1,x\n2,y\n3,z\n4,w\n", .csv))
        try session.set(RowID(original: 2), column: 1, to: "Z")
        try session.set(RowID(original: 0), column: 0, to: "9")
        try session.deleteRows([RowID(original: 1)])
        let row = try session.addRow(after: RowID(original: 0))
        try session.set(row, column: 1, to: "new")
        try session.set(RowID(original: 1), column: 0, to: "in a deleted row")
        let list = ChangeList(from: session.saved, to: session.current)
        #expect((0 ..< list.count).map { list[$0] } == [
            .init(kind: .changed, row: 1, column: "a", old: "1", new: "9"),
            .init(kind: .added, row: nil, column: nil, old: nil, new: " · new"),
            .init(kind: .deleted, row: 2, column: nil, old: "2 · y", new: nil),
            .init(kind: .changed, row: 3, column: "b", old: "z", new: "Z"),
        ])
    }

    @Test func comparesWithTheLastSave() throws {
        var session = try EditSession(open("a,b\n1,x\n2,y\n", .csv))
        let row = try session.addRow(after: nil)
        try session.set(RowID(original: 0), column: 0, to: "9")
        try session.deleteRows([RowID(original: 1)])
        session.markSaved(session.snapshot)
        #expect(ChangeList(from: session.saved, to: session.current).count == 0)
        session.undo()
        session.undo()
        try session.set(row, column: 0, to: "n")
        let list = ChangeList(from: session.saved, to: session.current)
        #expect((0 ..< list.count).map { list[$0] } == [
            .init(kind: .changed, row: nil, column: "a", old: "", new: "n"),
            .init(kind: .changed, row: 1, column: "a", old: "9", new: "1"),
            .init(kind: .added, row: 2, column: nil, old: nil, new: "2 · y"),
        ])
    }

    @Test func namesTheRowAndColumnOfJSONValues() throws {
        let file = try open(#"{"n": 1, "rows": [{"a": 1}, {"b": {"c": 2}, "a": 3}], "z": 4}"#, .json)
        for row in 0 ..< 2 { for column in 0 ..< 2 {
            guard let id = file.value(row: row, column: column) else { continue }
            #expect(file.row(of: id) == row && file.columnName(of: id) == ["a", "b"][column])
        } }
        let outside = file.allValues.filter { file.row(of: $0) == nil }.map(file.string)
        #expect(outside.contains("1") && outside.contains("4") && outside.count == 4)
    }
}

/// Random sequences of every kind of change with undo and redo, compared with a model that shares no code with the app.
/// The model keeps the whole table as text and a full copy of it for each step.
struct RandomSessionTests {
    private struct Row { var cells: [String]; let id: RowID; var ending: String; let anchor: Int }

    private struct Model {
        var rows: [Row]
        let head: String
        /// The number of the last original row if it has no line ending.
        let openEnd: Int?
        let usualEnding: String

        var text: String {
            guard let openEnd else { return head + rows.map { $0.cells.joined(separator: ",") + $0.ending }.joined() }
            // The last original row and those added after it are separated by line endings, not ended by them.
            let closed = rows.filter { $0.anchor != openEnd }, open = rows.filter { $0.anchor == openEnd }
            return head + closed.map { $0.cells.joined(separator: ",") + $0.ending }.joined()
                + open.map { $0.cells.joined(separator: ",") }.joined(separator: usualEnding)
        }
    }

    private static let texts = ["", "x", "0.50", "007", "a,b", "say \"hi\"", "two\nlines", "é", "e\u{301}", " ", "NA", "\r\n", "\""]
    private static func quoted(_ text: String) -> String { "\"" + text.unicodeScalars.map { $0 == "\"" ? "\"\"" : String($0) }.joined() + "\"" }
    private static func plain(_ text: String) -> String { text.unicodeScalars.contains { ",\"\n\r".unicodeScalars.contains($0) } ? quoted(text) : text }

    @Test(arguments: 0 ..< 60) func manySequencesMatchTheModel(group: UInt64) throws {
        for number in 0 ..< 20 { try run(seed: group * 100 + UInt64(number)) }
    }

    private func run(seed: UInt64) throws {
        var random = Seeded(state: seed &* 7919 &+ 5)
        func pick<T>(_ values: [T]) -> T { values[Int.random(in: 0 ..< values.count, using: &random)] }
        let endings = Bool.random(using: &random) ? [pick(["\n", "\r\n", "\r"])] : ["\n", "\r\n", "\r"]
        let columns = Int.random(in: 2 ... 4, using: &random), count = Int.random(in: 1 ... 8, using: &random)
        let usual = pick(endings), hasOpenEnd = Bool.random(using: &random)
        // A row never starts with a line feed here, so a lone \r before it stays a line ending of its own.
        let head = (0 ..< columns).map { "c\($0)" }.joined(separator: ",") + usual
        var model = Model(rows: (0 ..< count).map { number in
            let cells = (0 ..< columns).map { _ in Bool.random(using: &random) ? Self.quoted(pick(Self.texts)) : Self.plain(pick(Self.texts)) }
            return .init(cells: cells, id: RowID(original: number), ending: pick(endings), anchor: number)
        }, head: head, openEnd: hasOpenEnd ? count - 1 : nil, usualEnding: usual)
        let original = model
        var session = try EditSession(open(model.text, .csv)), past: [Model] = [], future: [Model] = []

        for _ in 0 ..< 50 {
            let before = model
            switch Int.random(in: 0 ..< 10, using: &random) {
            case 0 ..< 2:
                #expect(session.canUndo == !past.isEmpty)
                session.undo()
                if let last = past.popLast() { future.append(model); model = last }
                continue
            case 2:
                #expect(session.canRedo == !future.isEmpty)
                session.redo()
                if let next = future.popLast() { past.append(model); model = next }
                continue
            case 3 ..< 5:
                let position = Int.random(in: -1 ..< model.rows.count, using: &random)
                let anchor = position < 0 ? -1 : model.rows[position].anchor
                let id = try session.addRow(after: position < 0 ? nil : model.rows[position].id)
                let ending = anchor < 0 ? usual : original.rows[anchor].ending
                model.rows.insert(.init(cells: Array(repeating: "", count: columns), id: id, ending: ending, anchor: anchor), at: position + 1)
            case 5:
                guard !model.rows.isEmpty else { continue }
                let gone = Set((0 ..< Int.random(in: 1 ... 3, using: &random)).map { _ in pick(model.rows).id })
                try session.deleteRows(Array(gone))
                model.rows.removeAll { gone.contains($0.id) }
            default:
                guard !model.rows.isEmpty else { continue }
                let position = Int.random(in: 0 ..< model.rows.count, using: &random), column = Int.random(in: 0 ..< columns, using: &random)
                let text = pick(Self.texts), row = model.rows[position]
                guard try session.set(row.id, column: column, to: text) else { continue }
                let first = row.id.original.map { original.rows[$0].cells[column] }
                let wasQuoted = first?.hasPrefix("\"") ?? false
                // Going back to the original text brings back how it was written.
                let isBack = first.map { Array($0.utf8) == Array((wasQuoted ? Self.quoted(text) : text).utf8) } ?? false
                model.rows[position].cells[column] = isBack ? first ?? "" : wasQuoted ? Self.quoted(text) : Self.plain(text)
            }
            past.append(before)
            future = []
        }

        try check(session, model, original: original, last: future.first ?? model)
    }

    /// - Parameter last: where the model is after all redo steps.
    private func check(_ start: EditSession, _ model: Model, original: Model, last: Model) throws {
        var session = start
        #expect(session.current.rowCount == model.rows.count)
        #expect((0 ..< session.current.rowCount).map(session.current.row(at:)) == model.rows.map(\.id))
        #expect(try session.current.composed().bytes == Array(model.text.utf8))
        let copy = try PropertyListDecoder().decode(EditSession.Record.self, from: PropertyListEncoder().encode(session.record))
        let recovered = try EditSession(bytes: session.current.original.bytes, record: copy, memory: .unlimited)
        #expect(try recovered.current.composed().bytes == Array(model.text.utf8))
        while session.canUndo { session.undo() }
        #expect(try session.current.composed().bytes == Array(original.text.utf8))
        #expect(!session.isDirty && ChangeList(from: session.saved, to: session.current).count == 0)
        while session.canRedo { session.redo() }
        #expect(try session.current.composed().bytes == Array(last.text.utf8))
    }
}
