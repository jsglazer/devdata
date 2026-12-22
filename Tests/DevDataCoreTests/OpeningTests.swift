@testable import DevDataCore
import Testing

struct OpeningTests {
    @Test(arguments: [
        ("a,b\n1,2\n3\n", DataFile.Kind.csv, 3), ("a,b\n1,2,3\n", .csv, 2), ("a,b\n\"x\ny\",1\n2\n", .csv, 4), ("a,b\n1,\"open\n2,3\n", .csv, 2),
        ("a,b\n1,\"x\"y\n", .csv, 2), ("a,b\r\n1,2\r\n3\r\n", .csv, 3), ("a,b\r1,2\r3\r", .csv, 3),
        ("[1,\n2,\n]", .json, 3), ("[1,\n// no\n2]", .json, 2), ("{\n\"a\": 1\n\"b\": 2}", .json, 3), ("{\"a\"\n1}", .json, 2), ("{\n1: 2}", .json, 2),
        ("[\n01]", .json, 2), ("[\n1.]", .json, 2), ("[\n1e]", .json, 2), ("[\n-]", .json, 2), ("[\ntru]", .json, 2), ("[\n\"a\nb\"]", .json, 2),
        ("[\n\"\\x\"]", .json, 2), ("[\n\"\\u12g4\"]", .json, 2), ("[1]\n\n2", .json, 3), ("\n[1", .json, 2), ("\n{\"a\": \"", .json, 2),
        ("[1}\n", .json, 1), ("[,1]", .json, 1), ("[1,,2]", .jsonc, 1), ("[1]\n/* open", .jsonc, 2), ("[1 / 2]", .jsonc, 1), ("{,}", .jsonc, 1), (
            "'a'",
            .json,
            1
        ),
    ]) func malformedFilesAreRefusedWithTheLine(text: String, kind: DataFile.Kind, line: Int) {
        guard case let .malformed(found, reason) = problem({ try open(text, kind) }) else { Issue.record("Not refused: \(text)"); return }
        #expect(found == line, "\(reason)")
    }

    @Test func emptyFilesAreRefused() {
        for kind in DataFile.Kind.allCases {
            #expect(problem { try open("", kind) } == .empty)
            #expect(problem { try open([0xEF, 0xBB, 0xBF], kind) } == .empty)
            #expect(problem { try open("\n\n", kind) } == .empty)
        }
    }

    @Test func unclearEncodingsAreAsked() throws {
        #expect(problem { try open([0x61, 0x0A, 0xE9], .csv) } == .encodingUnclear([.windows1252, .latin1]))
        // 0x81 means nothing in Windows-1252.
        #expect(problem { try open([0x61, 0x0A, 0x81], .csv) } == .encodingUnclear([.latin1]))
        #expect(problem { try open([0x61, 0, 0x0A, 0], .csv) } == .encodingUnclear([.utf16LittleEndian, .utf16BigEndian, .utf8]))
        #expect(try open([0x61, 0x0A, 0x80], .csv, .windows1252).texts == [["€"]])
        #expect(try open([0x61, 0x0A, 0xE9], .csv, .latin1).texts == [["é"]])
    }

    @Test func invalidBytesAreRefusedWithTheLine() {
        let mark: [UInt8] = [0xEF, 0xBB, 0xBF]
        for bad: [UInt8] in [[0x80], [0xC3], [0xC0, 0x80], [0xED, 0xA0, 0x80], [0xF4, 0x90, 0x80, 0x80], [0xE2, 0x82]] {
            guard case .malformed(line: 3, _) = problem({ try open(mark + Array("a\nb\n".utf8) + bad, .csv) })
            else { Issue.record("Not refused: \(bad)"); continue }
        }
        // Half of a surrogate pair, and half of a code unit.
        for bad: [UInt8] in [[0x00, 0xD8], [0x00, 0xDC], [0x61]] {
            guard case .malformed(line: 2, _) = problem({ try open([0xFF, 0xFE, 0x61, 0, 0x0A, 0] + bad, .csv) })
            else { Issue.record("Not refused: \(bad)"); continue }
        }
        guard case .malformed(line: 2, _) = problem({ try open([0x61, 0x0A, 0x81], .csv, .windows1252) }) else { Issue.record("0x81 accepted"); return }
        guard case .unsupported = problem({ try open([0xFF, 0xFE, 0, 0, 0x61, 0, 0, 0], .csv) }) else { Issue.record("UTF-32 accepted"); return }
    }

    /// Our own check has to agree with Swift's on every short sequence of interesting bytes.
    @Test func utf8CheckAgreesWithSwift() {
        let bytes: [UInt8] = [
            0x00,
            0x7F,
            0x80,
            0x8F,
            0x90,
            0x9F,
            0xA0,
            0xBF,
            0xC1,
            0xC2,
            0xDF,
            0xE0,
            0xE1,
            0xEC,
            0xED,
            0xEE,
            0xEF,
            0xF0,
            0xF1,
            0xF3,
            0xF4,
            0xF5,
        ]
        for a in bytes { for b in bytes { for c in bytes { for d in bytes {
            let sequence = [a, b, c, d]
            if (TextEncoding.utf8.firstInvalidByte(in: sequence) == nil) != (String(validating: sequence, as: UTF8.self) != nil) { Issue.record("\(sequence)") }
        } } } }
    }

    @Test func everySingleByteSurvivesDecodingAndEncoding() throws {
        for encoding in [TextEncoding.latin1, .windows1252] {
            for byte in UInt8.min ... .max {
                guard encoding.firstInvalidByte(in: [byte]) == nil else { #expect(encoding.decode([byte]) == nil); continue }
                #expect(try encoding.encode(#require(encoding.decode([byte]))).get() == [byte])
            }
        }
    }

    @Test func separatorComesFromTheHeader() throws {
        #expect(try open("a;b\n1,5;2\n", .csv).separator == .semicolon)
        #expect(try open("a,b\n1;5,2\n", .csv).separator == .comma)
        #expect(try open("\"x;y;z\",b\n1,2\n", .csv).separator == .comma)
        // The header alone would say comma, but only semicolons fit the rows.
        #expect(try open("a,b,c;d\n1;2\n", .csv).columns == ["a,b,c", "d"])
        #expect(try DataFile(bytes: Array("a;b\n1;2\n".utf8), options: .init(kind: .csv, separator: .comma)).columns == ["a;b"])
    }

    @Test func csvTable() throws {
        let file = try open("a,\"b \"\"q\"\"\"\n1,\"x\ny\"\n,\"\"\n", .csv)
        #expect(file.columns == ["a", "b \"q\""])
        #expect(file.texts == [["1", "x y"], ["", ""]])
        #expect(try file.string(#require(file.value(row: 0, column: 1))) == "x\ny")
    }

    @Test func jsonTables() throws {
        let rows = try open(#"[{"a": 1, "b": "x"}, {"b": null, "c": [1, 2]}, {}, {"\u0061": 4}]"#, .json)
        #expect(rows.columns == ["a", "b", "c"])
        #expect(rows.texts == [["1", "x", nil], [nil, "null", "[1, 2]"], [nil, nil, nil], ["4", nil, nil]])
        let inside = try open(#"{"n": 1, "list": [1], "rows": [{"a": 1}, {"a": 2}]}"#, .json)
        #expect(inside.texts == [["1"], ["2"]])
        #expect(try open("[1, 2]", .json).hasTable == false)
    }

    @Test func duplicateAndLookalikeKeysAreAllShown() throws {
        let file = try open("[{\"a\": 1, \"a\": 2}, {\"a\": 3}, {\"\u{E9}\": 4, \"e\u{301}\": 5}]", .json)
        #expect(file.columns.count == 4)
        #expect(file.columns.prefix(2) == ["a", "a (2)"])
        #expect(file.texts == [["1", "2", nil, nil], ["3", nil, nil, nil], [nil, nil, "4", "5"]])
    }

    @Test func deepNestingDoesNotOverflow() throws {
        let depth = 200_000
        #expect(try open(String(repeating: "[", count: depth) + String(repeating: "]", count: depth), .json).valueCount == depth)
    }

    @Test func longCellsAreCutAtAWholeCharacter() throws {
        let file = try open("a\n" + String(repeating: "é", count: 500) + "\n", .csv)
        #expect(file.preview(row: 0, column: 0, limit: 201) == String(repeating: "é", count: 100) + "…")
    }

    @Test func refusesWhenMemoryIsShort() {
        let text = Array(("a\n" + String(repeating: "1\n", count: 1000)).utf8)
        let short = MemoryGuard { MemoryGuard.reserve + 100 }
        guard case .notEnoughMemory = problem({ try DataFile(bytes: text, options: .init(kind: .csv), memory: short) })
        else { Issue.record("Not refused"); return }
    }

    @Test func openingCanBeCancelled() async {
        let text = Array(("a\n" + String(repeating: "1\n", count: 200_000)).utf8)
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try DataFile(bytes: text, options: .init(kind: .csv)).rowCount
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

struct EditTests {
    @Test func typesAreKept() throws {
        var edited = try EditedFile(open(#"[1, "a", true, null, {}]"#, .json))
        for bad in ["", "x", "01", "1.", ".5", "+1", "1e", "0x1", "1 ", "NaN", "١"] {
            #expect(throws: EditProblem.notANumber(bad)) { try edited.set(ValueID(number: 1), to: bad) }
        }
        #expect(throws: EditProblem.notTrueOrFalse("yes")) { try edited.set(ValueID(number: 3), to: "yes") }
        #expect(throws: EditProblem.isNull) { try edited.set(ValueID(number: 4), to: "1") }
        #expect(throws: EditProblem.isContainer) { try edited.set(ValueID(number: 5), to: "1") }
        #expect(edited.edits.isEmpty)
        try edited.set(ValueID(number: 1), to: "2.50")
        try edited.set(ValueID(number: 2), to: "3")
        #expect(try edited.composed().bytes == Array(#"[2.50, "3", true, null, {}]"#.utf8))
    }

    @Test func charactersTheEncodingLacksAreRefused() throws {
        var edited = try EditedFile(open([0x61, 0x0A, 0xE9], .csv, .latin1))
        let id = try #require(edited.original.value(row: 0, column: 0))
        #expect(throws: EditProblem.notEncodable(character: "€", encoding: .latin1)) { try edited.set(id, to: "5 €") }
        #expect(edited.string(id) == "é")
    }

    /// Swift calls these two equal, but their bytes differ.
    @Test func changingOnlyTheFormOfAnAccentIsAnEdit() throws {
        var edited = try EditedFile(open("a\n\u{E9}\n", .csv))
        try edited.set(#require(edited.original.value(row: 0, column: 0)), to: "e\u{301}")
        #expect(try edited.composed().bytes == Array("a\ne\u{301}\n".utf8))
    }

    @Test func anEmptyValueInTheOnlyColumnStaysARow() throws {
        var edited = try EditedFile(open("a\n1\n2\n", .csv))
        try edited.set(#require(edited.original.value(row: 0, column: 0)), to: "")
        #expect(try edited.composed().bytes == Array("a\n\"\"\n2\n".utf8))
    }
}
