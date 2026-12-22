import DevDataCore
@testable import DevDataDrawings
import DevDrawCore
import DevDrawRender
import Foundation
import Testing

struct DrawingSessionTests {
    private typealias Query = DevDataDrawings.DrawingSession.NewQuery
    private typealias Session = DevDataDrawings.DrawingSession

    /// As DevDraw writes it, with fields that no version knows at every level.
    static let drawing = """
    {
      "format": "devdraw",
      "version": 1,
      "future": {"x": 1.50},
      "data": [
        {"alias": "m", "path": "../out/results.json", "unknown": [1, 2.0], "queries": [
          {"name": "se_x", "table": "rows", "query": "se WHERE term = \\"x\\"", "note": "caf\\u00e9"},
          {"name": "all", "table": "rows", "query": "est"}
        ], "values": {
          "all": "1.0, 0.50",
          "n": "120",
          "se_x": "0.1"
        }},
        {"alias": "a", "path": "a.csv"}
      ],
      "pages": [
        {"id": "p", "objects": [
          {"id": "s1", "type": "rectangle", "x": 1.00, "y": 2, "width": 100, "height": 50, "text": ["n is %m.n%", "SE: %m.se_x%"], "mine": null}
        ]}
      ]
    }

    """
    private static let json = #"{"n": 120, "rows": [{"term": "x", "est": 1.0, "se": 0.10}, {"term": "z", "est": 0.50, "se": 0.20}]}"#
    private let source: LinkedSource

    init() throws { source = try LinkedSource(bytes: Array(Self.json.utf8), path: "results.json") }

    private func open(_ text: String = drawing) throws -> Session { try Session(bytes: Array(text.utf8)) }
    private func text(_ session: Session) -> String { String(bytes: session.bytes, encoding: .utf8) ?? "" }
    private func message(_ body: () throws -> Void) -> String { do { try body(); return "no error" } catch { return error.userMessage } }

    /// What is different between two texts: the lines of the first and of the second.
    private func difference(_ old: String, _ new: String) -> [String] {
        let change = new.components(separatedBy: "\n").difference(from: old.components(separatedBy: "\n"))
        return change.removals.map { if case let .remove(_, line, _) = $0 { "-" + line } else { "" } }
            + change.insertions.map { if case let .insert(_, line, _) = $0 { "+" + line } else { "" } }
    }

    @Test func anEditChangesTheQueryAndItsResultOnly() throws {
        var session = try open()
        try session.set(Query(name: "se_x", table: "rows", text: "se SORT se DESC"), in: "m", replacing: "se_x", source: source)
        #expect(difference(Self.drawing, text(session)) == [
            #"-      {"name": "se_x", "table": "rows", "query": "se WHERE term = \"x\"", "note": "caf\u00e9"},"#, #"-      "se_x": "0.1""#,
            #"+      {"name": "se_x", "table": "rows", "query": "se SORT se DESC", "note": "caf\u00e9"},"#, #"+      "se_x": "0.20, 0.10""#,
        ])
        #expect(session.isDirty && session.canUndo)
        #expect(session.data.files[0].queries.map(\.result) == ["0.20, 0.10", "1.0, 0.50"] && session.savedData.files[0].queries[0].result == "0.1")
        try session.undo()
        #expect(text(session) == Self.drawing && !session.isDirty)
        try session.redo()
        #expect(session.data.files[0].queries[0].text == "se SORT se DESC")
    }

    @Test func queriesAreAddedRenamedAndRemoved() throws {
        var session = try open()
        try session.set(Query(name: "k", table: "rows", text: "term"), in: "m", replacing: nil, source: source)
        try session.set(Query(name: "zz", table: "rows", text: "est"), in: "m", replacing: "all", source: source)
        try session.removeQuery("se_x", in: "m")
        #expect(difference(Self.drawing, text(session)) == [
            #"-      {"name": "se_x", "table": "rows", "query": "se WHERE term = \"x\"", "note": "caf\u00e9"},"#,
            #"-      {"name": "all", "table": "rows", "query": "est"}"#, #"-      "all": "1.0, 0.50","#, #"-      "n": "120","#, #"-      "se_x": "0.1""#,
            #"+      {"name": "zz", "table": "rows", "query": "est"},"#, #"+      {"name": "k", "table": "rows", "query": "term"}"#,
            #"+      "zz": "1.0, 0.50","#, #"+      "k": "x, z","#, #"+      "n": "120""#,
        ])
    }

    @Test func aFileWithoutQueriesGetsItsFirstOne() throws {
        var session = try open()
        let table = try LinkedSource(bytes: Array("x,y\n1,2\n3,4\n".utf8), path: "a.csv")
        try session.set(Query(name: "x", table: "", text: "x WHERE y > 2"), in: "a", replacing: nil, source: table)
        #expect(difference(Self.drawing, text(session)) == [
            #"-    {"alias": "a", "path": "a.csv"}"#, #"+    {"alias": "a", "path": "a.csv", "queries": ["#,
            #"+      {"name": "x", "query": "x WHERE y > 2"}"#, #"+    ], "values": {"#, #"+      "x": "3""#, "+    }}",
        ])
        try session.removeQuery("x", in: "a")
        #expect(session.data.files[1].queries.isEmpty)
    }

    @Test func aNameThatALabelUsesStays() throws {
        var session = try open()
        let refusal = message { try session.set(Query(name: "new", table: "rows", text: "se"), in: "m", replacing: "se_x", source: source) }
        #expect(refusal.contains("%m.se_x%") && refusal.contains("s1"))
        #expect(text(session) == Self.drawing && !session.canUndo)
        #expect(session.labels(using: "all", in: "m").isEmpty && session.labels(using: "se_x", in: "m") == ["s1"])
    }

    @Test(arguments: [
        ("two words", "rows", "se", "Use letters"), ("n", "rows", "se", "already used"), ("all", "rows", "se", "already used"),
        ("q", "rows", "se WHERE", "Expected"), ("q", "rows", "nothing", "no column"), ("q", "none", "se", "no table"),
    ])
    func whatDevDrawWouldRejectIsRefused(name: String, table: String, query: String, reason: String) throws {
        var session = try open()
        #expect(message { try session.set(Query(name: name, table: table, text: query), in: "m", replacing: nil, source: source) }.contains(reason))
        #expect(text(session) == Self.drawing)
        #expect(session.problem(with: Query(name: "q", table: "", text: "x"), in: "nowhere", replacing: nil, source: nil) != nil)
    }

    @Test func withoutTheDataFileTheOldResultStays() throws {
        var session = try open()
        try session.set(Query(name: "se_x", table: "rows", text: "est"), in: "m", replacing: "se_x", source: nil)
        #expect(session.data.files[0].queries[0].text == "est" && session.data.files[0].queries[0].result == "0.1")
        try session.set(Query(name: "every", table: "", text: "est"), in: "m", replacing: "all", source: nil)
        #expect(session.data.files[0].queries[1].result == "1.0, 0.50" && session.data.files[0].queries[1].table.isEmpty)
        try session.set(Query(name: "new", table: "rows", text: "est"), in: "m", replacing: nil, source: nil)
        #expect(session.data.files[0].queries[2].result == nil)
        #expect(message { try session.set(Query(name: "n", table: "rows", text: "est"), in: "m", replacing: nil, source: nil) }.contains("already used"))
        #expect(message { try session.set(Query(name: "k", table: "rows", text: "SELECT a"), in: "m", replacing: nil, source: nil) }.contains("should end"))
    }

    @Test func aQueryOnSeveralLinesBecomesOneLine() throws {
        var session = try open()
        try session.set(Query(name: "k", table: "rows", text: "se\nWHERE\tterm = \"x\""), in: "m", replacing: nil, source: source)
        #expect(session.data.files[0].queries[2].text == "se WHERE term = \"x\"")
    }

    @Test func aCrashKeepsTheChanges() throws {
        var session = try open()
        try session.removeQuery("all", in: "m")
        session.markSaved(session.snapshot)
        let saved = session.bytes
        try session.removeQuery("se_x", in: "m")
        let again = try Session(bytes: session.originalBytes, record: session.record, memory: .unlimited)
        #expect(again.isDirty && !again.canUndo && again.bytes == session.bytes && again.savedBytes(memory: .unlimited) == saved)
        #expect(again.savedData.files[0].queries.map(\.name) == ["se_x"])
    }

    @Test func theLinkedFileIsFoundFromTheDrawing() throws {
        let drawing = URL(filePath: "/a/b/plan.devdraw")
        #expect(try LinkedSource.location(of: "../out/r.json", in: drawing).path == "/a/out/r.json")
        #expect(message { _ = try LinkedSource.location(of: "/etc/r.json", in: drawing) }.contains("relative"))
        #expect(message { _ = try LinkedSource.location(of: "../secret.txt", in: drawing) }.contains("can be linked"))
    }

    /// The same drawing in other layouts, as other programs could write it.
    private static let layouts = [
        drawing, drawing.replacingOccurrences(of: "\n", with: "\r\n"),
        drawing.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(),
        drawing.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined()
            .replacingOccurrences(of: "\": ", with: "\":").replacingOccurrences(of: ", \"", with: ",\""),
        drawing.replacingOccurrences(of: ", \"", with: "\n,\t\"").replacingOccurrences(of: "{\"", with: "{ \""),
        drawing.replacingOccurrences(of: "\"se_x\": \"0.1\"", with: "\"se\\u005fx\"  :  \"0\\u002e1\""),
    ]

    /// Random edits in every layout. The bytes outside "data" stay, DevDraw's checker passes, and undoing everything gives the original.
    @Test(arguments: layouts.indices) func randomEditsKeepEverythingElse(layout: Int) throws {
        let original = Self.layouts[layout], start = try open(original)
        let outside = try #require(original.range(of: "\"data\"")).lowerBound, pages = try #require(original.range(of: "\"pages\"")).lowerBound
        let before = Array(original[..<outside].utf8), after = Array(original[pages...].utf8)
        for seed in 0 ..< 40 {
            var random = Seeded(state: UInt64(seed * 31 + layout + 1)), session = start, versions = [start.bytes]
            for _ in 0 ..< 12 {
                let names = session.data.files[0].queries.map(\.name), old = names.randomElement(using: &random)
                let columns = ["se", "est", "term", "est WHERE term = \"none\"", "term WHERE se < 0.15 UNIQUE"]
                let free = ["b", "c", "zz", "é"].filter { !names.contains($0) }.randomElement(using: &random)
                let query = Query(name: "", table: "rows", text: columns.randomElement(using: &random) ?? "")
                switch Int.random(in: 0 ..< 4, using: &random) {
                case 0: if let old { try session.removeQuery(old, in: "m") }
                case 1: if let free { try session.set(.init(name: free, table: query.table, text: query.text), in: "m", replacing: nil, source: source) }
                case 2: if let old { try session.set(.init(name: old, table: query.table, text: query.text), in: "m", replacing: old, source: source) }
                default: if let old, let free, old != "se_x" { try session.set(
                        .init(name: free, table: query.table, text: query.text), in: "m", replacing: old, source: source,
                    ) }
                }
                if session.bytes != versions.last { versions.append(session.bytes) }
                #expect(session.bytes.starts(with: before) && session.bytes.reversed().starts(with: after.reversed()))
                #expect(DrawingChecker.passes(DrawingChecker.check(session.bytes)))
            }
            // Everything that a query does not own is still there.
            let end = text(session)
            for part in ["\"unknown\"", "2.0", "results.json"] { #expect(end.contains(part)) }
            for version in versions.dropLast().reversed() { try session.undo(); #expect(session.bytes == version) }
            #expect(!session.canUndo && !session.isDirty)
        }
    }

    @Test func otherVersionsAndDamagedDataAreRefused() {
        #expect(message { _ = try open(Self.drawing.replacingOccurrences(of: "\"version\": 1", with: "\"version\": 2")) }.contains("newer version"))
        #expect(message { _ = try open(Self.drawing.replacingOccurrences(of: "\"alias\": \"a\"", with: "\"alias\": \"m\"")) }
            .contains("cannot use the linked data"))
    }
}
