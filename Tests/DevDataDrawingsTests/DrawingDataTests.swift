import DevDataCore
import DevDataDrawings
import Testing

struct DrawingDataTests {
    private func read(data: String?) throws -> DrawingData {
        let member = data.map { ", \"data\": \($0)" } ?? ""
        return try DrawingData(bytes: Array("{\"format\": \"devdraw\", \"version\": 1, \"pages\": [{\"id\": \"p\", \"objects\": []}]\(member)}".utf8))
    }

    private func refusal(_ body: () throws -> DrawingData) -> String? {
        do { _ = try body() } catch { return (error as? OpenProblem)?.message }
        return nil
    }

    @Test func filesAndQueriesAreListedInOrder() throws {
        let files = try read(data: """
        [{"alias": "results", "path": "../output/results.json", "queries": [
            {"name": "se_x", "table": "rows", "query": "se WHERE  term = \\"x\\""}, {"name": "all", "query": "'the est' unique sort year desc"}
        ], "values": {"n": "120"}}, {"alias": "a", "path": "a.csv"}]
        """).files
        #expect(files.map(\.alias) == ["results", "a"])
        #expect(files.map(\.path) == ["../output/results.json", "a.csv"])
        #expect(files[1].queries.isEmpty)
        #expect(files[0].queries.map(\.name) == ["se_x", "all"])
        #expect(files[0].queries.map(\.table) == ["rows", ""])
        // The exact text, spaces included.
        #expect(files[0].queries.map(\.devDrawText) == ["se WHERE  term = \"x\"", "'the est' unique sort year desc"])
    }

    @Test func aQueryThatDevDrawRefusesIsListedButNotCopied() throws {
        let query = try #require(read(data: #"[{"alias": "a", "path": "a.csv", "queries": [{"name": "q", "query": "SELECT x"}]}]"#).files.first?.queries.first)
        #expect(query.text == "SELECT x")
        #expect(query.problem != nil)
        #expect(query.devDrawText == nil)
    }

    @Test func aDrawingWithoutDataHasNoFiles() throws {
        #expect(try read(data: nil).files.isEmpty)
        #expect(try read(data: "[]").files.isEmpty)
    }

    @Test(arguments: ["{}", #"[{"alias": "a"}]"#, #"[{"alias": "a", "path": "a.csv", "queries": [{"name": "no spaces", "query": "x"}]}]"#])
    func damagedDataIsReportedAndNotShownAsEmpty(data: String) throws {
        let message = try #require(refusal { try read(data: data) })
        #expect(message.hasPrefix("DevDraw cannot use the linked data"))
    }

    @Test func otherFilesAreRefused() {
        #expect(refusal { try DrawingData(bytes: Array("[1]".utf8)) }?.contains("not a DevDraw drawing") == true)
        #expect(refusal { try DrawingData(bytes: Array(#"{"format": "devdraw", "version": 2, "pages": []}"#.utf8)) }?.contains("newer version") == true)
    }

    @Test func drawingsAreKnownByTheirExtension() {
        #expect(DrawingData.isDrawing(fileName: "Plan.DevDraw"))
        #expect(!DrawingData.isDrawing(fileName: "devdraw.json"))
    }
}
