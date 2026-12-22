@testable import DevDataCore
import Foundation
import Testing

private func id(_ number: Int) -> UUID { UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(number))) }
private func date(_ second: Int) -> Date { Date(timeIntervalSince1970: Double(second)) }
private func query(_ number: Int, _ name: String, _ sql: String = "SELECT 1", at second: Int = 0) -> SavedQuery {
    SavedQuery(id: id(number), name: name, sql: sql, changed: date(second))
}

private func collection(_ number: Int, _ path: String, _ columns: [String], _ queries: [SavedQuery]? = nil) -> QueryCollection {
    QueryCollection(id: id(number), file: FileClues(path: path, columns: columns), fileChanged: date(0), queries: queries ?? [query(100 + number, "q")])
}

private let dropbox = "/Users/ann/Library/CloudStorage/Dropbox/"

struct QueryMatchingTests {
    @Test(arguments: [
        ("/Users/ann/Library/CloudStorage/Dropbox/a/b.csv", "Dropbox:a/b.csv"),
        ("/Users/bob/Library/CloudStorage/Dropbox-Personal/a/b.csv", "Dropbox:a/b.csv"),
        ("/Users/bob/Dropbox/a/b.csv", "Dropbox:a/b.csv"),
        ("/Users/bob/Dropbox (Personal)/a/b.csv", "Dropbox:a/b.csv"),
        ("/Users/ann/Library/Mobile Documents/com~apple~CloudDocs/b.csv", "iCloud:com~apple~CloudDocs/b.csv"),
        ("/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs/b.csv", "iCloud:com~apple~CloudDocs/b.csv"),
        ("/Users/ann/Dev/b.csv", "home:Dev/b.csv"),
        ("/Users/ann/Dropbox.csv", "home:Dropbox.csv"),
        ("/Volumes/Stick/b.csv", "disk:Stick/b.csv"),
        ("/private/var/mobile/Containers/Shared/AppGroup/1234/File Provider Storage/b.csv", nil),
        ("/b.csv", nil),
    ] as [(String, String?)])
    func aPlaceIsTheSameOnEachDevice(path: String, place: String?) { #expect(SyncPlace.of(path) == place) }

    struct Case: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let path: String
        var columns = ["id", "est", "se"]
        var chosen: Int?
        let known: [QueryCollection]
        let expected: QueryMatch
    }

    private static let columns = ["id", "est", "se"]
    private static let results = collection(1, dropbox + "2023/results.csv", columns)

    @Test(arguments: [
        Case(testDescription: "same place", path: dropbox + "2023/results.csv", known: [results], expected: .attached(id(1))),
        Case(testDescription: "another device", path: "/Users/bob/Dropbox/2023/results.csv", known: [results], expected: .attached(id(1))),
        Case(testDescription: "a device without paths", path: "/private/var/x/results.csv", known: [results], expected: .attached(id(1))),
        Case(testDescription: "renamed", path: dropbox + "2023/final.csv", known: [results], expected: .ask([id(1)])),
        Case(testDescription: "moved, or a second file with the same name", path: dropbox + "2024/results.csv", known: [results], expected: .ask([id(1)])),
        Case(testDescription: "a copy outside the sync folder", path: "/Users/ann/Downloads/results.csv", known: [results], expected: .ask([id(1)])),
        Case(
            testDescription: "two files with the same name, each at its place", path: dropbox + "2024/results.csv",
            known: [results, collection(2, dropbox + "2024/results.csv", columns)], expected: .attached(id(2)),
        ),
        Case(
            testDescription: "two files with the same name, on a device without paths", path: "/private/var/x/results.csv",
            known: [results, collection(2, dropbox + "2024/results.csv", columns)], expected: .ask([id(1), id(2)]),
        ),
        Case(
            testDescription: "one more column", path: dropbox + "2023/results.csv", columns: columns + ["p"], known: [results], expected: .attached(id(1)),
        ),
        Case(testDescription: "other columns at the same place", path: dropbox + "2023/results.csv", columns: ["x"], known: [results], expected: .ask([id(1)])),
        Case(
            testDescription: "one more column, without paths", path: "/private/var/x/results.csv", columns: columns + ["p"], known: [results],
            expected: .ask([id(1)]),
        ),
        Case(testDescription: "nothing in common", path: dropbox + "other.csv", columns: ["x", "y"], known: [results], expected: .none),
        Case(testDescription: "only the name", path: dropbox + "2024/results.csv", columns: ["x", "y"], known: [results], expected: .none),
        Case(
            testDescription: "made on two devices before they met", path: dropbox + "2023/results.csv",
            known: [results, collection(2, dropbox + "2023/results.csv", columns)], expected: .ask([id(1), id(2)]),
        ),
        Case(testDescription: "chosen before", path: dropbox + "2024/results.csv", chosen: 1, known: [results], expected: .attached(id(1))),
        Case(testDescription: "chosen: none of these", path: dropbox + "2024/results.csv", chosen: 9, known: [results], expected: .none),
        Case(testDescription: "chosen, but another file now", path: dropbox + "2024/results.csv", columns: ["x"], chosen: 1, known: [results],
             expected: .ask([id(1)])),
        Case(testDescription: "no queries left", path: dropbox + "2023/results.csv", known: [collection(1, dropbox + "2023/results.csv", columns, [])],
             expected: .none),
    ])
    func queriesFindTheirFile(_ test: Case) {
        let clues = FileClues(path: test.path, columns: test.columns)
        #expect(QueryMatch(clues, chosen: test.chosen.map(id), in: test.known) == test.expected)
        #expect(QueryMatch(clues, chosen: test.chosen.map(id), in: test.known.reversed()).isSame(as: test.expected), "The order makes no difference")
    }

    @Test func aPlaceIsRememberedAndCanBeForgotten() {
        var results = Self.results
        results.note(FileClues(path: "/Users/bob/Desktop/new.csv", columns: ["id"]), at: date(5))
        #expect(results.file == FileClues(name: "new.csv", places: ["Dropbox:2023/results.csv", "home:Desktop/new.csv"], columns: ["id"]))
        results.forget(places: ["Dropbox:2023/results.csv"], at: date(6))
        #expect(results.file.places == ["home:Desktop/new.csv"] && results.fileChanged == date(6))
    }
}

private extension QueryMatch {
    func isSame(as other: QueryMatch) -> Bool {
        if case let .ask(mine) = self, case let .ask(theirs) = other { return Set(mine) == Set(theirs) }
        return self == other
    }
}

struct QueryMergeTests {
    private func with(_ queries: [SavedQuery]) -> QueryCollection { collection(1, dropbox + "a.csv", ["a"], queries) }

    /// Merges both ways and expects the same.
    private func merged(_ one: [SavedQuery], _ other: [SavedQuery], base: [SavedQuery]?, countsDeletions: Bool = true) -> [String] {
        let base = base.map(with)
        let result = QueryCollection.merged(with(one), with(other), base: base, countsDeletions: countsDeletions)
        #expect(result == .merged(with(other), with(one), base: base, countsDeletions: countsDeletions))
        #expect(result == .merged(result, result, base: base, countsDeletions: countsDeletions), "Nothing more to do")
        return result.queries.map { "\($0.name): \($0.sql)" }
    }

    @Test func eachDeviceKeepsWhatTheOtherAdded() {
        let old = query(1, "old")
        #expect(merged([old, query(2, "b")], [old, query(3, "c")], base: [old]) == ["b: SELECT 1", "c: SELECT 1", "old: SELECT 1"])
        #expect(merged([old, query(2, "x", "A", at: 1)], [old, query(3, "x", "B", at: 2)], base: [old]) == ["old: SELECT 1", "x: B", "x (2): A"])
    }

    @Test func aChangeOnOneSideWins() {
        let old = query(1, "q", "old"), new = query(1, "q", "new", at: 5)
        #expect(merged([old], [new], base: [old]) == ["q: new"])
        #expect(merged([], [old], base: [old]) == [], "Deleted")
        #expect(merged([], [new], base: [old]) == ["q: new"], "Changed after it was deleted elsewhere")
        #expect(merged([], [old], base: nil) == ["q: old"])
        #expect(merged([], [old], base: [old], countsDeletions: false) == ["q: old"], "The other device may never have seen it")
    }

    @Test func twoChangesOfOneQueryAreBothKept() {
        let old = query(1, "q", "old"), one = query(1, "q", "one", at: 5), two = query(1, "q", "two", at: 7)
        for base in [[old], nil] { #expect(merged([one], [two], base: base) == ["q: two", "q (2): one"]) }
        let first = QueryCollection.merged(with([one]), with([two]), base: with([old]))
        #expect(QueryCollection.merged(first, with([one]), base: nil).queries.count <= 3)
        #expect(Set(first.queries.map(\.id)).count == 2)
    }

    /// Two or three devices make random changes. No text that a device wrote last may disappear unless it was deleted.
    @Test(arguments: 0 ..< 300) func nothingIsLost(seed: Int) {
        var random = Seeded(state: UInt64(seed) &* 7919 &+ 3)
        let base = (1 ... 4).map { query($0, "q\($0)", "base \($0)") }
        func device(_ letter: String) -> [SavedQuery] {
            base.compactMap { old in
                switch Int.random(in: 0 ..< 4, using: &random) {
                case 0: nil
                case 1: SavedQuery(id: old.id, name: old.name, sql: "\(letter) \(old.name)", changed: date(.random(in: 1 ..< 4, using: &random)))
                default: old
                }
            } + (Bool.random(using: &random) ? [query(letter == "A" ? 10 : 20, "new", "\(letter) new", at: .random(in: 1 ..< 4, using: &random))] : [])
        }
        let one = device("A"), other = device("B")
        let texts = Set(merged(one, other, base: base).map { $0.split(separator: ": ").last.map(String.init) ?? "" })
        for sql in (one + other).map(\.sql) where !sql.hasPrefix("base") { #expect(texts.contains(sql)) }
        for old in base { #expect(texts.contains(old.sql) == (one.contains(old) && other.contains(old))) }
    }
}

struct OpenLinkTests {
    private func open(_ link: String) -> String {
        guard let url = URL(string: link) else { return "no URL" }
        do { return try OpenLink(url).path } catch { return "\(error)" }
    }

    @Test(arguments: [
        ("devdata://open?file=/Users/ann/a%20b%2Bc.csv", "/Users/ann/a b+c.csv"),
        ("devdata://open?file=/Users/ann/x/../%C3%BC.json", "/Users/ann/ü.json"),
        ("DEVDATA://open?file=/a.csv", "/a.csv"),
        ("devdata://open?file=/a.csv&sql=DELETE%20FROM%20data", "/a.csv"),
        ("devdata://open?file=a.csv", "noFile"), ("devdata://open", "noFile"), ("devdata://open?file=/", "noFile"),
        ("devdata://open?file=/a.csv&file=/b.csv", "noFile"), ("devdata://open?file=/a%00.csv", "noFile"),
        ("devdata://run?file=/a.csv", "unknown"), ("devdata://open/more?file=/a.csv", "unknown"), ("file:///a.csv", "unknown"),
    ])
    func aLinkOnlyNamesAFile(link: String, expected: String) { #expect(open(link) == expected) }
}
