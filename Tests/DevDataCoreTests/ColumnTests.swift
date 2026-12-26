@testable import DevDataCore
import Foundation
import Testing

struct ColumnTests {
    private func session(_ text: String, _ kind: DataFile.Kind = .csv) throws -> EditSession { try EditSession(open(text, kind)) }
    private func text(_ session: EditSession) throws -> String { try String(validating: session.current.composed().bytes, as: UTF8.self) ?? "invalid" }

    @Test func insertedColumnsAreEmptyAndCanBeFilled() throws {
        let file = "a,b\r\n1,\"x\"\r\n\r\n2,y"
        var session = try session(file)
        try session.insertColumn(named: "n,1", at: 1)
        #expect(session.current.columns == ["a", "n,1", "b"] && session.current.columnCount == 3)
        #expect(try text(session) == "a,\"n,1\",b\r\n1,,\"x\"\r\n\r\n2,,y")
        try session.set(session.current.row(at: 1), column: 1, to: "say \"hi\"")
        try session.set(session.current.row(at: 0), column: 2, to: "z")
        #expect(session.current.text(session.current.row(at: 1), column: 1) == "say \"hi\"")
        #expect(session.current.preview(session.current.row(at: 0), column: 2) == "z")
        #expect(try text(session) == "a,\"n,1\",b\r\n1,,\"z\"\r\n\r\n2,\"say \"\"hi\"\"\",y")
        for _ in 0 ..< 3 { session.undo() }
        #expect(try text(session) == file && !session.isDirty)
    }

    @Test func movedAndDeletedColumnsKeepTheirBytes() throws {
        let file = "a;b;c\n\"1\";\"x;\n\"\"y\"\"\"; 3 \n4;;6\n"
        var session = try session(file)
        #expect(try !session.moveColumn(from: 1, to: 1), "The same place is no step")
        try session.moveColumn(from: 0, to: 2)
        #expect(try text(session) == "b;c;a\n\"x;\n\"\"y\"\"\"; 3 ;\"1\"\n;6;4\n")
        try session.deleteColumn(at: 0)
        #expect(try text(session) == "c;a\n 3 ;\"1\"\n6;4\n")
        session.undo()
        try session.moveColumn(from: 2, to: 0)
        #expect(try text(session) == file)
        #expect(!session.current.hasOtherColumns)
    }

    @Test func theLastColumnStaysAndItsEmptyCellsStayRecords() throws {
        var session = try session("a,b\n1,\n2,y\n")
        try session.deleteColumn(at: 0)
        #expect(try text(session) == "b\n\"\"\ny\n")
        #expect(throws: EditProblem.lastColumn) { try session.deleteColumn(at: 0) }
        #expect(session.current.rowCount == 2)
    }

    @Test func otherEncodingsAndTheByteOrderMarkStay() throws {
        let mark: [UInt8] = [0xFF, 0xFE]
        let bytes = try mark + TextEncoding.utf16LittleEndian.encode("é,b\r\n1,2\r\n").get()
        var session = try EditSession(open(bytes, .csv))
        try session.moveColumn(from: 1, to: 0)
        try session.insertColumn(named: "ü", at: 2)
        #expect(try session.current.composed().bytes == mark + TextEncoding.utf16LittleEndian.encode("b,é,ü\r\n2,1,\r\n").get())
        var latin = try EditSession(open(TextEncoding.latin1.encode("a\né\n").get(), .csv, .latin1))
        #expect(throws: EditProblem.notEncodable(character: "€", encoding: .latin1)) { try latin.insertColumn(named: "€", at: 0) }
        try latin.insertColumn(named: "n", at: 0)
        #expect(throws: EditProblem.notEncodable(character: "€", encoding: .latin1)) { try latin.set(latin.current.row(at: 0), column: 0, to: "€") }
    }

    @Test func jsonColumnsAreRefused() throws {
        var session = try session(#"[{"a": 1, "b": 2}]"#, .json)
        #expect(throws: EditProblem.columnsAreFixed) { try session.insertColumn(named: "n", at: 0) }
        #expect(throws: EditProblem.columnsAreFixed) { try session.deleteColumn(at: 0) }
        #expect(throws: EditProblem.columnsAreFixed) { try session.moveColumn(from: 0, to: 1) }
        #expect(!session.isDirty)
    }

    @Test func theReviewListsColumnsAndTheirCells() throws {
        var session = try session("a,b,c,d\n1,2,3,4\n5,6,7,8\n")
        try session.set(session.current.row(at: 0), column: 1, to: "in a deleted column")
        try session.deleteColumn(at: 1)
        try session.moveColumn(from: 0, to: 2)
        try session.insertColumn(named: "n", at: 0)
        try session.set(session.current.row(at: 1), column: 0, to: "new")
        try session.set(session.current.row(at: 0), column: 1, to: "9")
        let list = ChangeList(from: session.saved, to: session.current)
        #expect((0 ..< list.count).map { list[$0] } == [
            .init(kind: .columnAdded, row: nil, column: "n", old: nil, new: "Column 1"),
            .init(kind: .columnDeleted, row: nil, column: "b", old: "Column 2", new: nil),
            .init(kind: .columnMoved, row: nil, column: "a", old: "Column 1", new: "Column 4"),
            .init(kind: .changed, row: 1, column: "c", old: "3", new: "9"),
            .init(kind: .changed, row: 2, column: "n", old: nil, new: "new"),
        ])
        session.markSaved(session.snapshot)
        #expect(ChangeList(from: session.saved, to: session.current).count == 0)
        for _ in 0 ..< 3 { session.undo() }
        let back = ChangeList(from: session.saved, to: session.current)
        #expect((0 ..< back.count).map { back[$0].kind } == [.columnDeleted, .changed])
    }

    @Test func recordsThatDoNotFitAreRefused() throws {
        let file = try open("a,b\n1,x\n", .csv)
        func refuses(_ columns: EditedFile.ColumnRecord, _ file: DataFile) {
            #expect(throws: (any Error).self) {
                try EditedFile(file, repeating: .init(values: [:], deleted: [], added: [], addedAfter: [:], columns: columns))
            }
        }
        refuses(.init(names: [], cells: [], order: []), file)
        refuses(.init(names: [], cells: [], order: [0, 0]), file)
        refuses(.init(names: [], cells: [], order: [0, 2]), file)
        refuses(.init(names: [], cells: [], order: [0, -1]), file)
        refuses(.init(names: ["n"], cells: [], order: [0, -1]), file)
        refuses(.init(names: ["n"], cells: [[1: "x"]], order: [0, -1]), file)
        try refuses(.init(names: [], cells: [], order: [0]), open(#"[{"a": 1, "b": 2}]"#, .json))
    }

    // MARK: Random sequences

    private struct Row { let id: RowID; var fields: [ColumnID: String] }

    /// Keeps every field as it has to be in the file. Shares no code with the app.
    private struct Model {
        var names: [ColumnID: String]
        var columns: [ColumnID]
        var rows: [Row]

        var text: String {
            func line(_ fields: [ColumnID: String]) -> String {
                let texts = columns.map { fields[$0] ?? "" }
                return (texts == [""] ? "\"\"" : texts.joined(separator: ",")) + "\n"
            }
            return line(names) + rows.map { line($0.fields) }.joined()
        }
    }

    private static let texts = ["", "x", "0.50", "a,b", "say \"hi\"", "two\nlines", "é", "e\u{301}", " ", "NA"]
    private static func quoted(_ text: String) -> String { "\"" + text.replacing("\"", with: "\"\"") + "\"" }
    private static func plain(_ text: String) -> String { text.unicodeScalars.contains { ",\"\n".unicodeScalars.contains($0) } ? quoted(text) : text }

    @Test(arguments: 0 ..< 40) func manySequencesMatchTheModel(group: UInt64) throws {
        for number in 0 ..< 20 { try run(seed: group * 100 + UInt64(number)) }
    }

    // One step of each kind, like the scanners one switch.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private func run(seed: UInt64) throws {
        var random = Seeded(state: seed &* 7907 &+ 3)
        let width = Int.random(in: 2 ... 4, using: &random), columns = (0 ..< width).map(ColumnID.init(number:))
        var model = Model(names: [:], columns: columns, rows: [])
        for column in columns { model.names[column] = "c\(column.number)" }
        for number in 0 ..< Int.random(in: 1 ... 6, using: &random) {
            var row = Row(id: RowID(original: number), fields: [:])
            for column in columns {
                let text = Self.texts.randomElement(using: &random) ?? ""
                row.fields[column] = Bool.random(using: &random) ? Self.quoted(text) : Self.plain(text)
            }
            model.rows.append(row)
        }
        let original = model
        var session = try EditSession(open(model.text, .csv)), past: [Model] = [], future: [Model] = []
        for _ in 0 ..< 40 {
            let before = model
            let place = Int.random(in: 0 ..< model.columns.count, using: &random)
            switch Int.random(in: 0 ..< 12, using: &random) {
            case 0, 1:
                session.undo()
                if let last = past.popLast() { future.append(model); model = last }
                continue
            case 2:
                session.redo()
                if let next = future.popLast() { past.append(model); model = next }
                continue
            case 3, 4:
                let name = Self.texts.randomElement(using: &random) ?? "", place = Int.random(in: 0 ... model.columns.count, using: &random)
                let id = try session.insertColumn(named: name, at: place)
                model.names[id] = Self.plain(name)
                model.columns.insert(id, at: place)
            case 5:
                guard model.columns.count > 1 else { continue }
                try session.deleteColumn(at: place)
                model.columns.remove(at: place)
            case 6, 7:
                let new = Int.random(in: 0 ..< model.columns.count, using: &random)
                guard try session.moveColumn(from: place, to: new) else { #expect(place == new); continue }
                model.columns.insert(model.columns.remove(at: place), at: new)
            case 8:
                let row = Int.random(in: -1 ..< model.rows.count, using: &random)
                let id = try session.addRow(after: row < 0 ? nil : model.rows[row].id)
                model.rows.insert(.init(id: id, fields: [:]), at: row + 1)
            case 9:
                guard let row = model.rows.indices.randomElement(using: &random) else { continue }
                session.deleteRows([model.rows.remove(at: row).id])
            default:
                guard let row = model.rows.indices.randomElement(using: &random) else { continue }
                let id = model.rows[row].id, column = model.columns[place], text = Self.texts.randomElement(using: &random) ?? ""
                guard try session.set(id, column: place, to: text) else { continue }
                let first = id.isAdded ? nil : original.rows[id.number].fields[column]
                model.rows[row].fields[column] = first?.hasPrefix("\"") == true ? Self.quoted(text) : Self.plain(text)
            }
            past.append(before)
            future = []
        }

        #expect(try text(session) == model.text)
        let copy = try PropertyListDecoder().decode(EditSession.Record.self, from: PropertyListEncoder().encode(session.record))
        let recovered = try EditSession(bytes: session.current.original.bytes, record: copy, memory: .unlimited)
        #expect(try text(recovered) == model.text)
        // Every cell on screen is what a reader of the saved file finds.
        let saved = try session.current.composed(), current = session.current
        #expect(saved.columns == current.columns)
        for position in 0 ..< current.rowCount { for column in 0 ..< current.columnCount {
            let expected = saved.value(row: position, column: column).map(saved.string)
            #expect(current.text(current.row(at: position), column: column) == expected)
        } }
        while session.canUndo { session.undo() }
        #expect(try text(session) == original.text)
        #expect(!session.isDirty && ChangeList(from: session.saved, to: session.current).count == 0)
        while session.canRedo { session.redo() }
        #expect(try text(session) == (future.first ?? model).text)
    }
}
