@testable import DevDataCore
import Testing

/// Every value of every fixture is edited once, and every byte outside it has to stay the same.
struct RoundTripTests {
    struct Fixture: CustomTestStringConvertible, Sendable {
        let name: String
        let kind: DataFile.Kind
        let bytes: [UInt8]
        var encoding: TextEncoding?
        var testDescription: String { name }

        init(_ name: String, _ kind: DataFile.Kind, _ text: String, as encoding: TextEncoding = .utf8, mark: Bool = false, choose: Bool = false) throws {
            self.name = name
            self.kind = kind
            bytes = try (mark ? encoding.byteOrderMark : []) + encoding.encode(text).get()
            self.encoding = choose ? encoding : nil
        }
    }

    static let fixtures: [Fixture] = {
        let accents = "name,city\nJosé,Doña Ana\nÅsa,\"Malmö, S\"\n"
        let json = "[\n  {\"a\": 0.50, \"b\": \"é\\u00e9\\n\"},\n  {\"a\": 1e-5, \"b\": \"\"}\n]\n"
        do {
            return try [
                Fixture("CSV LF", .csv, "a,b\n1,x\n2,y\n"),
                Fixture("CSV CRLF", .csv, "a,b\r\n1,x\r\n2,y\r\n"),
                Fixture("CSV mixed line endings", .csv, "a,b\r\n1,x\n2,y\r3,z\r\n"),
                Fixture("CSV no last newline", .csv, "a,b\n1,x\n2,y"),
                Fixture("CSV ends in an empty field", .csv, "a,b\n1,"),
                Fixture("CSV quotes", .csv, "\"a\",b\n\"1\",\"x \"\"y\"\", z\"\n2,5\" pipe\n\"\",\n"),
                Fixture("CSV line breaks inside fields", .csv, "a,b\n\"one\ntwo\",x\n\"three\r\nfour\",y\n"),
                Fixture("CSV numbers", .csv, "a,b\n0.50,007\n9007199254740993,1e-5\n-0,+1\n"),
                Fixture("CSV empty lines", .csv, "\n\na,b\n\n1,x\n\r\n2,y\n\n\n"),
                Fixture("CSV one column", .csv, "a\n1\n\"\"\n3\n"),
                Fixture("CSV semicolon", .csv, "a;b\n1,5;x\n2,5;\"y;z\"\n"),
                Fixture("CSV UTF-8", .csv, accents),
                Fixture("CSV UTF-8 with mark", .csv, accents, mark: true),
                Fixture("CSV UTF-16 LE", .csv, accents, as: .utf16LittleEndian, mark: true),
                Fixture("CSV UTF-16 BE", .csv, accents, as: .utf16BigEndian, mark: true),
                Fixture("CSV UTF-16 without mark", .csv, accents, as: .utf16LittleEndian, choose: true),
                Fixture("CSV UTF-16 with lookalike units", .csv, "a,b\n\u{222C},\u{0A2C}\u{2C0A}\n", as: .utf16LittleEndian, mark: true),
                Fixture("CSV Latin-1", .csv, accents, as: .latin1, choose: true),
                Fixture("CSV Windows-1252", .csv, "a,b\n“quoted”,€5\n–,Œ\n", as: .windows1252, choose: true),
                Fixture("JSON", .json, json),
                Fixture("JSON CRLF with mark", .json, "{\r\n\t\"a\" : [1,2 , 3],\r\n\"b\":null}\r\n", mark: true),
                Fixture("JSON UTF-16", .json, json, as: .utf16BigEndian, mark: true),
                Fixture("JSON number texts", .json, "[0.50, 9007199254740993, 1e-5, -0, 1E+400, 0.1000]"),
                Fixture("JSON escapes", .json, #"["\u0041\ud83d\ude00", "\/\"\\\b\f\n\r\t", "😀", "\ud800"]"#),
                Fixture("JSON duplicate keys", .json, #"[{"a": 1, "a": 2, "\u0061": 3}]"#),
                Fixture("JSON single value", .json, "  true "),
                Fixture("JSONC", .jsonc, """
                // first
                [
                  /* before */ {"a": 1 /* after */, "b": "x // no comment"}, // end of line
                  // on its own, with "quotes", [ and {
                  {"a": 2, "b": "/* no */",},
                ] /* last */ //
                """),
            ]
        } catch { fatalError("A fixture cannot be written in its encoding: \(error)") }
    }()

    @Test(arguments: fixtures) func editingOneValueChangesOnlyItsBytes(_ fixture: Fixture) throws {
        let file = try open(fixture.bytes, fixture.kind, fixture.encoding)
        var tested = 0
        for id in file.allValues {
            for new in ["7", "false", "true", "a \"b\", c;\n", ""] {
                var edited = EditedFile(file)
                guard (try? edited.set(id, to: new)) != nil, !edited.edits.isEmpty else { continue }
                let result = try edited.composed()
                let range = file.text.byteRange(file.range(of: id))
                #expect(result.bytes.starts(with: fixture.bytes[..<range.lowerBound]))
                #expect(result.bytes.suffix(fixture.bytes.count - range.upperBound).elementsEqual(fixture.bytes[range.upperBound...]))
                #expect(result.string(id) == new)
                #expect(file.allValues.allSatisfy { $0 == id || !isScalar($0, file) || result.string($0) == file.string($0) })
                tested += 1
            }
        }
        #expect(tested > 0)
    }

    private func isScalar(_ id: ValueID, _ file: DataFile) -> Bool {
        guard case let .json(index, _) = file.content else { return true }
        return ![.object, .array].contains(index.kind(id.number, in: file.text))
    }

    @Test(arguments: fixtures) func withoutEditsTheBytesAreTheSame(_ fixture: Fixture) throws {
        let edited = try EditedFile(open(fixture.bytes, fixture.kind, fixture.encoding))
        #expect(try edited.composed().bytes == fixture.bytes)
    }
}

/// Random edits of a random table, compared with a model that shares no code with the app: it builds the whole file from its own list of cells.
struct RandomEditTests {
    @Test(arguments: 0 ..< 40) func csvMatchesTheModel(seed: UInt64) throws {
        var random = Seeded(state: seed)
        let texts = ["", "x", "0.50", "007", "a,b", "say \"hi\"", "two\nlines", "é", "e\u{301}", " ", "NA", "\r\n", "\""]
        func quoted(_ text: String) -> String { "\"" + text.unicodeScalars.map { $0 == "\"" ? "\"\"" : String($0) }.joined() + "\"" }
        let ending = ["\n", "\r\n", "\r"].randomElement(using: &random) ?? "\n"
        let columns = Int.random(in: 2 ... 5, using: &random), rows = Int.random(in: 1 ... 12, using: &random)
        var cells: [(raw: String, isQuoted: Bool)] = (0 ..< rows * columns).map { _ in
            let text = texts.randomElement(using: &random) ?? ""
            let needs = text.unicodeScalars.contains { ",\"\n\r".unicodeScalars.contains($0) }
            return needs || Bool.random(using: &random) ? (quoted(text), true) : (text, false)
        }
        func model() -> String {
            let header = (0 ..< columns).map { "c\($0)" }.joined(separator: ",")
            return ([header] + (0 ..< rows).map { row in cells[row * columns ..< (row + 1) * columns].map(\.raw).joined(separator: ",") })
                .joined(separator: ending) + ending
        }
        let original = model(), originalCells = cells
        var edited = try EditedFile(open(original, .csv))
        for _ in 0 ..< 100 {
            let cell = Int.random(in: 0 ..< cells.count, using: &random)
            let id = try #require(edited.original.value(row: cell / columns, column: cell % columns))
            if Int.random(in: 0 ..< 4, using: &random) == 0 {
                try edited.set(id, to: edited.original.string(id))
                cells[cell] = originalCells[cell]
            } else {
                let text = texts.randomElement(using: &random) ?? ""
                let isSame = Array(edited.original.string(id).utf8) == Array(text.utf8)
                try edited.set(id, to: text)
                let needs = text.unicodeScalars.contains { ",\"\n\r".unicodeScalars.contains($0) }
                cells[cell].raw = isSame ? originalCells[cell].raw : needs || originalCells[cell].isQuoted ? quoted(text) : text
            }
        }
        #expect(try edited.composed().bytes == Array(model().utf8))
        for id in edited.original.allValues { try edited.set(id, to: edited.original.string(id)) }
        #expect(edited.edits.isEmpty)
        #expect(try edited.composed().bytes == Array(original.utf8))
    }

    @Test(arguments: 0 ..< 40) func jsoncMatchesTheModel(seed: UInt64) throws {
        var random = Seeded(state: seed &+ 1000)
        let fillers = ["", " ", "\n", "/* , ] */", "// \" [\n", "\r\n\t"]
        let numbers = ["0.50", "1e-5", "9007199254740993", "-0", "12"], strings = ["\"\"", "\"x\"", "\"\\u0041\"", "\"é\"", "\"]\""]
        var literals: [String] = [], fixed = ["["]
        for index in 0 ..< 30 {
            literals.append(((index.isMultiple(of: 2) ? numbers : strings).randomElement(using: &random)) ?? "0")
            fixed[index] += fillers.randomElement(using: &random) ?? ""
            fixed.append((fillers.randomElement(using: &random) ?? "") + (index < 29 ? "," : "]"))
        }
        func model() -> String { zip(fixed, literals).map { $0 + $1 }.joined() + (fixed.last ?? "") }
        var edited = try EditedFile(open(model(), .jsonc))
        for _ in 0 ..< 100 {
            let index = Int.random(in: 0 ..< 30, using: &random)
            let new = index.isMultiple(of: 2) ? "\(Int.random(in: -99 ... 99, using: &random)).250" : "t\"\(Int.random(in: 0 ... 99, using: &random))\\\n"
            try edited.set(ValueID(number: index + 1), to: new)
            literals[index] = index.isMultiple(of: 2) ? new : "\"t\\\"" + new.filter(\.isNumber) + "\\\\\\n\""
        }
        #expect(try edited.composed().bytes == Array(model().utf8))
    }
}
