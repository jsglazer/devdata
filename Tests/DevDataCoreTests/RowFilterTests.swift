@testable import DevDataCore
import Dispatch
import Testing

struct RowFilterTests {
    private func rows(_ pattern: String, in file: EditedFile, column: Int? = nil, ignoresCase: Bool = true) async throws -> [Int] {
        try await RowFilter(pattern: pattern, column: column, ignoresCase: ignoresCase).positions(in: file)
    }

    struct Search: Sendable {
        let pattern: String
        var column: Int?
        var ignoresCase = true
        let expected: [Int]
    }

    @Test(arguments: [
        Search(pattern: "^x$", expected: [0, 3]), Search(pattern: "^x$", ignoresCase: false, expected: [0]), Search(
            pattern: "x",
            column: 1,
            expected: [0, 2, 3],
        ),
        Search(pattern: "^$", expected: [1]), Search(pattern: "^$", column: 0, expected: []), Search(pattern: "y\nz", expected: [2]),
        Search(pattern: "say \"hi\"", expected: [1]), Search(pattern: "é", expected: [3]), Search(pattern: "nothing", expected: []),
        // Nothing may match across cells, and the neighbour is not visible.
        Search(pattern: "1.*x", expected: []), Search(pattern: "(?<=1)x", expected: []), Search(pattern: "(?<!.)x", expected: [0, 2, 3]),
        Search(pattern: "\\bx", expected: [0, 2, 3]),
    ])
    func searchesEachCellOnItsOwn(_ search: Search) async throws {
        let file = try EditedFile(open("a,b,c\n1,x,-\n\"say \"\"hi\"\"\",,-\n3,\"x y\nz\",-\né,X,-\n", .csv))
        #expect(try await rows(search.pattern, in: file, column: search.column, ignoresCase: search.ignoresCase) == search.expected)
    }

    @Test func seesUnsavedChanges() async throws {
        var session = try EditSession(open("a\n1\n2\n3\n", .csv))
        try session.set(RowID(original: 0), column: 0, to: "new")
        let row = try session.addRow(after: RowID(original: 2))
        try session.set(row, column: 0, to: "new too")
        session.deleteRows([RowID(original: 1)])
        #expect(try await rows("new", in: session.current) == [0, 2])
        #expect(try await rows("^[12]$", in: session.current) == [])
    }

    @Test func aMissingJSONValueIsNotAnEmptyOne() async throws {
        let file = try EditedFile(open(#"[{"a": "", "b": "\u0041"}, {"b": 0.50}, {"a": null}]"#, .json))
        #expect(try await rows("^$", in: file) == [0])
        #expect(try await rows("^A$", in: file, ignoresCase: false) == [0])
        #expect(try await rows("^0\\.50$", in: file) == [1])
        #expect(try await rows("null", in: file) == [2])
    }

    @Test func keepsTheOrderOfManyRows() async throws {
        let file = try EditedFile(open("a\n" + (0 ..< 20000).map { "\($0)\n" }.joined(), .csv))
        #expect(try await rows("7$", in: file) == Array(stride(from: 7, to: 20000, by: 10)))
    }

    @Test func aBrokenExpressionIsRefused() { #expect(throws: FilterProblem.notAPattern) { try RowFilter(pattern: "(a") } }

    @Test func givingUpIsNotTakenForNoMatch() async throws {
        let file = try EditedFile(open("a\nx\n" + String(repeating: "ab", count: 1_000_000) + "\n", .csv))
        await #expect(throws: FilterProblem.tooComplex(row: 2)) { try await rows("(a|b)*c", in: file) }
    }

    /// This expression would need longer than the age of the universe.
    @Test(.timeLimit(.minutes(1))) func aSlowExpressionCanBeCancelled() async throws {
        let file = try EditedFile(open("a\n" + String(repeating: "a", count: 200) + "b\n", .csv))
        let task = Task.detached { try await RowFilter(pattern: "(a+)+$").positions(in: file) }
        // Cancelled from a thread of its own: on a Mac with few cores the search can hold every thread that tasks run on.
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(50)) { task.cancel() }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
