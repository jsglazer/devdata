import DevDataCore
@testable import DevDataDrawings
import DevDataSQL
import DevDrawCore
import Foundation
import Testing

private func file(_ text: String, _ kind: DataFile.Kind = .csv) throws -> EditedFile {
    try EditedFile(DataFile(bytes: Array(text.utf8), options: .init(kind: kind)))
}

/// Generator with a fixed seed, so a failure repeats.
struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ (state >> 29)
    }
}

struct DevDrawCopyTests {
    private static let csv = "x,State,p value,Sort,n\n10,MS,0.50,b,1\n9,TX,0.5,a,2\n,MS,NA,c,3\n100,ms,0.05,d,4\nNA,NA,1e-5,e,5\n"

    private func copied(_ sql: String, _ text: String = csv, _ kind: DataFile.Kind = .csv, naIsText: Bool = false) throws -> String {
        do {
            let copy = try DevDrawCopy(sql, in: file(text, kind), naIsText: naIsText)
            return copy.table.isEmpty ? copy.text : "\(copy.table): \(copy.text)"
        } catch let error as any UserProblem { return "– \(error.message)" }
    }

    @Test(arguments: [
        ("SELECT x FROM data", "x"),
        ("select X as y from DATA;", "x"),
        ("SELECT data.x FROM data WHERE State = 'MS'", #"x WHERE State = "MS""#),
        ("SELECT \"p value\" FROM data WHERE x > 9", #""p value" WHERE x > 9"#),
        ("SELECT x FROM data WHERE `Sort` <> 'a' AND 9 < x", #"x WHERE "Sort" != "a" AND x > 9"#),
        ("SELECT n FROM data WHERE x IS NULL", #"n WHERE x = "NA" OR x = """#),
        ("SELECT n FROM data WHERE NOT x IS NULL AND n >= 2", #"n WHERE x != "NA" AND n >= 2"#),
        ("SELECT n FROM data WHERE (State = 'MS' OR State = 'TX') AND x < 10", #"n WHERE State = "MS" AND x < 10 OR State = "TX" AND x < 10"#),
        ("SELECT n FROM data WHERE NOT (State = 'MS' OR x < 10)", #"n WHERE State != "MS" AND x >= 10"#),
        ("SELECT n FROM data WHERE State IN ('MS', 'TX')", #"n WHERE State = "MS" OR State = "TX""#),
        ("SELECT n FROM data WHERE n NOT IN (1, 2)", "n WHERE n != 1 AND n != 2"),
        ("SELECT n FROM data WHERE n BETWEEN 2 AND 4 AND x > -5", "n WHERE n >= 2 AND n <= 4 AND x > -5"),
        ("SELECT n FROM data WHERE n NOT BETWEEN 2 AND 4", "n WHERE n < 2 OR n > 4"),
        ("SELECT DISTINCT State FROM data WHERE State = 'MS' ORDER BY State DESC", #"State WHERE State = "MS" UNIQUE SORT State DESC"#),
        ("SELECT x FROM data ORDER BY x NULLS LAST", "x SORT x"),
        ("SELECT x FROM data ORDER BY x DESC", "x SORT x DESC"),
        ("SELECT n FROM data ORDER BY n", "n SORT n"),
        (#"SELECT n FROM data WHERE State != 'a "b" ''c'''"#, #"n WHERE State != "a ""b"" 'c'""#),
    ])
    func simpleQueriesAreTranslated(sql: String, expected: String) throws {
        let answer = try copied(sql)
        #expect(answer == expected, "\(answer)")
    }

    @Test(arguments: [
        ("SELECT * FROM data", "one column"), ("SELECT x, n FROM data", "one column only"), ("SELECT count(*) FROM data", "functions"),
        ("SELECT x + 1 FROM data", "calculations"), ("SELECT x FROM data LIMIT 3", "LIMIT"), ("SELECT x FROM data GROUP BY x", "GROUP"),
        ("SELECT x FROM data ORDER BY x, n", "one column only"), ("SELECT x FROM data ORDER BY 1", "by a column only"),
        ("SELECT x FROM data ORDER BY x", "NULLS LAST"), ("SELECT x FROM data ORDER BY x DESC NULLS FIRST", "NULLS LAST"),
        ("SELECT DISTINCT x FROM data ORDER BY n", "same column"), ("SELECT x FROM data WHERE State LIKE 'M%'", "LIKE"),
        ("SELECT x FROM data WHERE State = ''", "IS NULL"), ("SELECT x FROM data WHERE State = 'NA'", "IS NULL"),
        ("SELECT x FROM data WHERE NOT State != 'NA'", "IS NULL"), ("SELECT x FROM data WHERE x = n", "only with a number"),
        ("SELECT x FROM data WHERE x = 1 + 2", "calculations"), ("SELECT x FROM data WHERE x = (SELECT 1)", "only with a number"),
        ("SELECT x FROM data WHERE x IN (SELECT 1)", "SELECT inside"), ("SELECT x FROM data, data", "joins"), ("SELECT rowid FROM data", "row numbers"),
        ("SELECT nothing FROM data", "no column"), ("UPDATE data SET x = 1", "only reads"), ("SELECT x FROM data d", "no other names"),
        ("SELECT x FROM data; SELECT n FROM data", "Only one statement"), ("", "first"), ("SELECT DISTINCT \"p value\" FROM data", "SQL finds"),
        ("SELECT x FROM data WHERE State = 'a\nb'", "line break"),
    ])
    func everythingElseIsRefusedWithItsReason(sql: String, reason: String) throws {
        let answer = try copied(sql)
        #expect(answer.hasPrefix("– ") && answer.contains(reason), "\(answer)")
    }

    @Test func theTwoRulesForTextAndNumbersAreNotMixedUp() throws {
        // A minus sign comes before digits as a text. In SQL every text comes after the numbers.
        #expect(try copied("SELECT x FROM data WHERE x > 5", "x\n-a\n10\n").contains("SQL finds 2"))
        #expect(try copied("SELECT x FROM data WHERE x > 5", "x\na\n10\n") == "x WHERE x > 5")
        // DevDraw compares with 64 bits, SQL digit by digit.
        #expect(try copied("SELECT x FROM data WHERE x = 9007199254740993", "x\n9007199254740992\n").hasPrefix("– "))
    }

    @Test func filesThatDevDrawReadsDifferentlyAreRefused() throws {
        #expect(try copied("SELECT a FROM data", "a;b\n1;2\n").contains("semicolons"))
        #expect(try copied("SELECT a FROM data", "a\n1\n", naIsText: true).contains("NA is missing"))
        #expect(try copied("SELECT a FROM data", #"[{"a": {"b": 1}}]"#, .json).contains("no column"))
        #expect(try copied("SELECT a FROM data", #"[{"a": 1, "a": 2}]"#, .json).contains("cannot read"))
        #expect(try copied("SELECT a FROM \"my rows\"", #"{"my rows": [{"a": 1}]}"#, .json).contains("my rows"))
        let latin = try EditedFile(DataFile(bytes: [0x61, 0x0A, 0xE4, 0x0A], options: .init(kind: .csv, encoding: .latin1)))
        #expect(throws: DrawingProblem.self) { try DevDrawCopy("SELECT a FROM data", in: latin) }
    }

    @Test func tablesInsideJSONAreNamed() throws {
        let json = #"{"n": 5, "rows": [{"se": 0.50, "ok": true}, {"se": null, "ok": false}, {"ok": true}], "other": [{"se": 1}]}"#
        #expect(try copied("SELECT se FROM rows WHERE ok = TRUE", json, .json) == #"rows: se WHERE ok = "true""#)
        #expect(try copied("SELECT se FROM other", json, .json) == "other: se")
    }

    @Test func unsavedChangesCount() throws {
        var session = try EditSession(file("x\n1\n2\n").original)
        try session.set(session.current.row(at: 0), column: 0, to: "3")
        #expect(try DevDrawCopy("SELECT x FROM data WHERE x > 1", in: session.current).count == 2)
    }

    /// Random queries on random tables. Whatever is copied gives the same cells in both languages.
    @Test func bothLanguagesAgree() throws {
        var random = Seeded(state: 11), copies = 0
        let values = ["10", "9", "0.50", "0.5", " 9 ", "007", "1e1", "-3", "NA", "", "  ", "abc", "ABC", "-x", "MS", "ms", "é", "9a", "true"]
        func pick(_ list: [String]) -> String { list.randomElement(using: &random) ?? "" }
        func condition(_ depth: Int) -> String {
            switch Int.random(in: 0 ..< (depth > 0 ? 9 : 5), using: &random) {
            case 0: "\(pick(["a", "b"])) IS \(pick(["", "NOT "]))NULL"
            case 1: "\(pick(["a", "b"])) \(pick(["", "NOT "]))IN ('\(pick(values))', '\(pick(values))')"
            case 2: "\(pick(["a", "b"])) \(pick(["", "NOT "]))BETWEEN 5 AND '\(pick(values))'"
            case 3: "\(pick(["9", "0.5", "10.0"])) \(pick(["=", "<", ">="])) \(pick(["a", "b"]))"
            case 4: "\(pick(["a", "b"])) \(pick(["=", "!=", "<", "<=", ">", ">="])) '\(pick(values))'"
            case 5: "NOT (\(condition(depth - 1)))"
            default: "(\(condition(depth - 1)) \(pick(["AND", "OR"])) \(condition(depth - 1)))"
            }
        }
        for _ in 0 ..< 1500 {
            let isPlain = Bool.random(using: &random)
            let rows = (0 ..< Int.random(in: 0 ..< 9, using: &random))
                .map { _ in (0 ..< 2).map { _ in pick(isPlain ? ["1", "2", "3.5", "10", "NA"] : values) } }
            let text = "a,b\n" + rows.map { $0.joined(separator: ",") + "\n" }.joined()
            let sort = pick(["", " ORDER BY a NULLS LAST", " ORDER BY a DESC", " ORDER BY a"])
            let sql = "SELECT \(pick(["", "", "DISTINCT "]))a FROM data WHERE \(condition(2))\(sort)"
            let table = try file(text)
            guard let copy = try? DevDrawCopy(sql, in: table) else { continue }
            copies += 1
            let ours = try SQL.select(sql, in: table)
            let theirs = try TableQuery(copy.text).run(on: DataTable(columns: ["a", "b"], rows: rows))
            #expect(ours.rowCount == theirs.count)
            for (row, cell) in theirs.enumerated() {
                let trimmed = cell.trimmingCharacters(in: .whitespaces)
                #expect(ours.text(row: row, column: 0) == (trimmed.isEmpty || cell == "NA" ? nil : cell), "\(sql) → \(copy.text)")
            }
        }
        #expect(copies > 500, "\(copies)")
    }
}
