@testable import DevDataCore
@testable import DevDataSQL
import DevDataSQLChanges
import Foundation
import Testing

func file(_ text: String, _ kind: DataFile.Kind = .csv) throws -> DataFile { try DataFile(bytes: Array(text.utf8), options: .init(kind: kind)) }

func select(_ sql: String, _ file: DataFile, naIsText: Bool = false) throws -> [[String?]] {
    let result = try SQL.select(sql, in: EditedFile(file), naIsText: naIsText)
    return (0 ..< result.rowCount).map { row in result.columns.indices.map { result.text(row: row, column: $0) } }
}

/// The first column of a result as one text.
func column(_ sql: String, _ file: DataFile, naIsText: Bool = false) throws -> String {
    try select(sql, file, naIsText: naIsText).map { ($0.first ?? nil) ?? "NULL" }.joined(separator: "|")
}

func text(_ bytes: [UInt8]) -> String { String(validating: bytes, as: UTF8.self) ?? "not UTF-8" }

func message(_ body: () throws -> some Any) -> String {
    do { _ = try body(); return "no error" } catch { return (error as? SQLProblem)?.message ?? "\(error)" }
}

/// Compares two texts by the rule, written a second time without the code under test.
enum Reference {
    static func number(_ text: String) -> Decimal? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.wholeMatch(of: /[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?/) != nil else { return nil }
        return Decimal(string: trimmed, locale: Locale(identifier: "en_US_POSIX"))
    }

    static func compare(_ one: String, _ other: String) -> Int {
        switch (number(one), number(other)) {
        case let (first?, second?): first < second ? -1 : first > second ? 1 : 0
        case (_?, nil): -1
        case (nil, _?): 1
        case (nil, nil): one == other ? 0 : Array(one.utf8).lexicographicallyPrecedes(Array(other.utf8)) ? -1 : 1
        }
    }

    static func holds(_ one: String, _ sign: String, _ other: String) -> Bool {
        let order = compare(one, other)
        return switch sign {
        case "=": order == 0
        case "<>": order != 0
        case "<": order < 0
        case "<=": order <= 0
        case ">": order > 0
        default: order >= 0
        }
    }
}

struct RuleTests {
    private static let texts = [
        "10", "9", "0.5", "0.50", ".5", "5.", "5", "007", "7", "-1", "-0.0", "0", "+3", " 3 ", "1e2", "100", "1E-2", "0.01", "9007199254740993",
        "9007199254740992", "12345678901234567890.1", "12345678901234567890.2", "-10", "-9", "1e400", "abc", "Abc", "1a", "1,000", "é", "e", "-", ".", "1e",
        "zz",
    ]

    private func order(_ one: String, _ other: String) -> Int {
        Array(one.utf8).withUnsafeBytes { first in Array(other.utf8).withUnsafeBytes { ValueRule.compare(first, $0).signum() } }
    }

    @Test func comparesLikeTheReference() {
        for one in Self.texts where one != "1e400" {
            for other in Self.texts where other != "1e400" {
                #expect(order(one, other) == Reference.compare(one, other), "\(one) and \(other)")
                #expect((ValueRule.key(of: one) == ValueRule.key(of: other)) == (Reference.compare(one, other) == 0), "Keys of \(one) and \(other)")
            }
        }
        #expect(order("1e400", "9e399") == 1 && order("1e99999999999999999999", "1") == 1 && order("1e-99999999999999999999", "0") == 1)
    }

    /// The same condition on a column, and on the results of functions, where SQLite itself has no rule.
    @Test(arguments: ["=", "<>", "<", "<=", ">", ">="]) func everyWayToCompareFollowsTheRule(sign: String) throws {
        let texts = Self.texts
        let table = try file("v,w\n" + texts.map { "\"\($0)\",x" }.joined(separator: "\n") + "\n")
        let ways = [
            "v", "coalesce(v, 0)", "ifnull(v, 'x')", "CASE WHEN w = 'x' THEN v ELSE 0 END", "iif(w = 'x', v, 0)", "max(v, v)", "(SELECT v)", "v || ''",
            "(SELECT max(d.v) FROM data d WHERE d.rowid = data.rowid)", "nullif(v, 'none')", "coalesce(CASE w WHEN 'x' THEN v END, 1)", "data.v",
            "substr(v, 1)", "lower(v)", "\"coalesce\"(v, 0)", "coalesce(v, 0) COLLATE DEVDATA",
        ]
        for value in ["9", "0.5", "7", "'abc'", "'10'", "100"] {
            let plain = value.trimmingCharacters(in: ["'"])
            for way in ways {
                let expected = texts.filter { Reference.holds(way == "lower(v)" ? $0.lowercased() : $0, sign, plain) }
                #expect(try column("SELECT v FROM data WHERE \(way) \(sign) \(value)", table) == expected.joined(separator: "|"), "\(way) \(sign) \(value)")
            }
            let turned = ["<": ">", ">": "<", "<=": ">=", ">=": "<="][sign] ?? sign
            let expected = texts.filter { Reference.holds($0, sign, plain) }.joined(separator: "|")
            #expect(try column("SELECT v FROM data WHERE \(value) \(turned) coalesce(v, 0)", table) == expected)
            #expect(try column("SELECT x FROM (SELECT coalesce(v, 0) AS x FROM data) WHERE x \(sign) \(value)", table) == expected)
            #expect(try column("WITH t(x) AS (SELECT min(v) FROM data GROUP BY rowid) SELECT x FROM t WHERE x \(sign) \(value)", table).split(separator: "|")
                .count
                == expected.split(separator: "|").count)
        }
    }

    @Test func sortsAndGroupsByTheRule() throws {
        let table = try file("v,g\n10,a\nx,a\n9,b\nNA,b\n0.50,a\n,b\n0.5,b\nX,a\n")
        #expect(try column("SELECT v FROM data ORDER BY v", table) == "NULL|NULL|0.50|0.5|9|10|X|x")
        #expect(try column("SELECT v FROM data WHERE v IS NOT NULL ORDER BY coalesce(v, 0) DESC, rowid", table) == "x|X|10|9|0.50|0.5")
        #expect(try column("SELECT count(*) FROM data GROUP BY v ORDER BY v", table) == "2|2|1|1|1|1")
        #expect(try select("SELECT g, max(v), min(v), count(v) FROM data WHERE v < 'A' GROUP BY g ORDER BY g", table) == [
            ["a", "10", "0.50", "2"],
            ["b", "9", "0.5", "2"],
        ])
        #expect(try column("SELECT g FROM data GROUP BY g HAVING max(v) > 9 AND count(*) >= 4 AND count(*) < 10", table) == "a")
        #expect(try column("SELECT DISTINCT v FROM data WHERE v < 1", table) == "0.50")
        #expect(try column("SELECT v FROM data WHERE v IN (10, 0.5) ORDER BY rowid", table) == "10|0.50|0.5")
        #expect(try column("SELECT v FROM data WHERE v IN (0.5, 10)", table) == "10|0.50|0.5", "In the order of the file")
        #expect(try column("SELECT v FROM data WHERE coalesce(v, 1) IN (1, 10.0) ORDER BY rowid", table) == "10|NULL|NULL")
        #expect(try column("SELECT v FROM data WHERE v BETWEEN 9 AND 10 ORDER BY 1", table) == "9|10")
        #expect(try column("SELECT max(v) OVER (PARTITION BY g) FROM data WHERE v < 'A' ORDER BY rowid", table) == "10|9|10|9")
        #expect(try column("SELECT v FROM data WHERE v COLLATE NOCASE = 'x' ORDER BY rowid", table) == "x|X")
        #expect(try column("SELECT nullif(v, 0.5) FROM data WHERE v < 10 ORDER BY v, rowid", table) == "NULL|NULL|9")
    }

    @Test func blanksAndNAAreNull() throws {
        let table = try file("v\nNA\n\"\"\n\"  \"\n5\nna\n")
        #expect(try column("SELECT rowid FROM data WHERE v IS NULL", table) == "1|2|3")
        #expect(try column("SELECT rowid FROM data WHERE v IS NULL", table, naIsText: true) == "2|3")
        #expect(try column("SELECT v FROM data WHERE v > 1", table) == "5|na")
        #expect(try column("SELECT v FROM data WHERE v = 'NA'", table, naIsText: true) == "NA")
        #expect(try column("SELECT v FROM data WHERE v <> 5", table) == "na")
        #expect(try SQL.select("SELECT v FROM data WHERE v = 'NA' OR v = ''", in: EditedFile(table)).notes.count == 2)
        #expect(try SQL.select("SELECT v FROM data WHERE v = 'NA'", in: EditedFile(table), naIsText: true).notes.isEmpty)
    }

    /// A misspelled column in double quotes is an error, not a text that never matches.
    @Test func quotesAndNames() throws {
        let table = try file("State,Total \"Cost\",id,ID,,count\nMS,5,1,2,3,4\n")
        #expect(SQLNames(table).tables == [.init(name: "data", columns: ["State", "Total \"Cost\"", "id", "ID (2)", "column 5", "count"])])
        #expect(try column(#"SELECT "Total ""Cost""" FROM data WHERE State = 'MS' -- a comment; with 'quotes'"#, table) == "5")
        #expect(try column(#"SELECT "ID (2)" + [column 5] /* ; */ + `count` FROM data;"#, table) == "9")
        #expect(message { try select(#"SELECT * FROM data WHERE "Sttae" = 'MS'"#, table) }.hasPrefix("no such column: Sttae"))
        #expect(message { try select(#"SELECT * FROM data WHERE State = "MS""#, table) }.contains("single quotes"))
        let result = try SQL.select("SELECT max(id), count(*) AS n, State FROM data", in: EditedFile(table))
        #expect(result.columns == ["max(id)", "n", "State"])
        #expect(try column("SELECT 'it''s' || State FROM data WHERE State <> 'it''s'", table) == "it'sMS")
        #expect(try column("SELECT Größe FROM data WHERE Größe = 2", file("Größe\n2.0\n")) == "2.0")
    }

    @Test func wordsForTrueAndFalse() throws {
        let json = try file(#"[{"a": true, "n": 1}, {"a": false, "n": 2}, {"a": null, "n": 3}, {"n": 4}]"#, .json)
        #expect(try column("SELECT n FROM data WHERE a = TRUE", json) == "1")
        #expect(try column("SELECT n FROM data WHERE a <> true", json) == "2")
        #expect(try column("SELECT n FROM data WHERE a IS NULL", json) == "3|4")
        #expect(try column("SELECT b FROM data WHERE a = TRUE", file("a,b\nTRUE,1\ntrue,2\n")) == "1")
    }

    @Test func readsTheFileWithItsUnsavedChanges() throws {
        var session = try EditSession(file("a,b\n1,x\n2,y\n3,z\n"))
        try session.set(session.current.row(at: 0), column: 0, to: "9")
        session.deleteRows([session.current.row(at: 1)])
        let new = try session.addRow(after: session.current.row(at: 0))
        try session.set(new, column: 1, to: "n")
        let result = try SQL.select("SELECT rowid, a, b FROM data", in: session.current)
        #expect((0 ..< 3).map { row in (0 ..< 3).map { result.text(row: row, column: $0) } } == [["1", "9", "x"], ["2", nil, "n"], ["3", "3", "z"]])
    }

    @Test func joinsTheListsOfOneFile() throws {
        let people = (0 ..< 300).map { #"{"id": \#($0).0, "name": "p\#($0)"}"# }.joined(separator: ",")
        let orders = (0 ..< 900).map { #"{"person": "\#($0 % 450)", "sum": \#($0)}"# }.joined(separator: ",")
        let json = try file(#"{"people": [\#(people)], "n": 1, "Orders": [\#(orders)], "PEOPLE": [{"x": 1}], "empty": []}"#, .json)
        #expect(SQLNames(json).tables.map(\.name) == ["people", "Orders", "PEOPLE (2)"])
        #expect(try column("SELECT count(*) FROM people JOIN orders ON person = id", json) == "600")
        #expect(try column("SELECT sum(\"sum\") FROM people p, orders o WHERE o.person = p.id AND p.name = 'p7'", json) == "464")
        #expect(try column("SELECT count(*) FROM people LEFT JOIN orders ON person = id + 400 WHERE person IS NULL", json) == "250")
        #expect(try column("SELECT count(*) FROM people WHERE id IN (SELECT person FROM orders WHERE \"sum\" < 10)", json) == "10")
        #expect(try column("SELECT count(*) FROM people a JOIN people b ON a.name = upper(b.name) COLLATE NOCASE", json) == "300")
    }
}

struct SafetyTests {
    private static let refused = [
        "ATTACH 'x.db' AS x", "PRAGMA table_info(data)", "DROP TABLE data", "CREATE TABLE t(a)", "INSERT INTO data VALUES (1, 2)",
        "REPLACE INTO data VALUES (1, 2)",
        "VACUUM", "VACUUM INTO 'x.db'", "BEGIN", "EXPLAIN SELECT 1", "REINDEX", "ANALYZE", "DETACH main", "ALTER TABLE data RENAME TO x", "",
        "  -- nothing", ";", "WITH t AS (SELECT 1) INSERT INTO data SELECT 1, 2", "SELECT * FROM sqlite_master", "DELETE FROM sqlite_master",
        "SELECT * FROM pragma_table_info('data')", "SELECT load_extension('x')", "SELECT sqlite_version()", "SELECT * FROM json_each('[1]')",
        "SELECT randomblob(9)",
        "SELECT a FROM data; DELETE FROM data", "SELECT a FROM data; SELECT 1", "UPDATE data SET a = 1; UPDATE data SET b = 1", "SELECT ?1", "SELECT :a",
        "SELECT ‘x’", "SELECT 'x", "SELECT /* x", "UPDATE data SET rowid = 9", "SELECT * FROM nothing",
        "CREATE TRIGGER t AFTER DELETE ON data BEGIN SELECT 1; END",
    ]

    @Test(arguments: refused) func everythingElseIsRefused(sql: String) throws {
        let session = try EditSession(file("a,b\n1,x\n2,y\n"))
        let text = message { try SQLStatement.run(sql, on: session.snapshot, naIsText: false, memory: .unlimited) }
        #expect(text != "no error" && !text.contains("not authorized") && !text.contains("CAST"), "\(text)")
    }

    @Test(arguments: ["UPDATE data SET a = 1", "DELETE FROM data", "WITH t AS (SELECT 1) DELETE FROM data", "UPDATE data SET a = 1 WHERE 0"])
    func readingOnlyMeansOnlyReading(sql: String) throws {
        let table = try file("a,b\n1,x\n2,y\n")
        #expect(message { try SQL.select(sql, in: EditedFile(table)) } == SQLProblem.onlyReading.message)
    }

    @Test(arguments: [
        "WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM n) SELECT max(x) FROM n",
        "SELECT count(*) FROM data a, data b, data c, data d WHERE a.a + b.a + c.a + d.a < 0",
        "DELETE FROM data WHERE a IN (WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM n) SELECT x FROM n)",
        "SELECT count(*) FROM (SELECT a.a FROM data a, data b, data c ORDER BY a.a || b.a || c.a)",
    ])
    func endlessStatementsCanBeCancelled(sql: String) async throws {
        let session = try EditSession(file("a\n" + (0 ..< 3000).map { "\($0)\n" }.joined()))
        let task = Task.detached {
            let start = ContinuousClock.now
            let result = Result { _ = try SQLStatement.run(sql, on: session.snapshot, naIsText: false, memory: .unlimited) }
            return (result, ContinuousClock.now - start)
        }
        // Cancelled from a thread of its own: on a Mac with few cores these statements hold every thread that tasks run on.
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(150)) { task.cancel() }
        let (result, ended) = await task.value
        #expect(throws: CancellationError.self) { try result.get() }
        // Measured inside the task, so waiting for a free thread does not count.
        #expect(ended < .seconds(5))
    }

    @Test func aStatementStopsBeforeMemoryRunsOut() throws {
        let table = try file("a\n1\n")
        let sql = "WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM n) SELECT x FROM n"
        #expect(throws: OpenProblem.self) { try SQL.select(sql, in: EditedFile(table), memory: MemoryGuard { 1000 }) }
    }
}
