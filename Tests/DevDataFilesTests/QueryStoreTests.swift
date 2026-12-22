import DevDataCore
@testable import DevDataFiles
import Foundation
import Synchronization
import Testing

/// Two devices with one iCloud, always in a new temporary folder.
final class QueryStoreTests: Sendable {
    private final class Conflicts: ConflictVersions {
        private let waiting = Mutex<[URL: Data]>([:])
        func add(_ data: Data) { waiting.withLock { $0[URL(filePath: "/version \($0.count)")] = data } }
        func versions(of _: URL) -> [URL: Data] { waiting.withLock { $0 } }
        func remove(_ versions: [URL], of _: URL) { waiting.withLock { all in versions.forEach { all[$0] = nil } } }
        var count: Int { waiting.withLock { $0.count } }
    }

    private let folder = FileManager.default.temporaryDirectory.appending(path: "devdata-\(UUID().uuidString)")
    private let conflicts = Conflicts(), id = UUID(), isSignedIn = Mutex(true)
    private var cloud: URL { folder.appending(path: "Cloud") }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func device(_ name: String) -> QueryStore {
        QueryStore(local: folder.appending(path: name), cloud: { [self] in isSignedIn.withLock { $0 } ? cloud : nil }, conflicts: conflicts)
    }

    private func set(_ name: String, _ sql: String, on store: QueryStore, at second: Double = 1) async throws {
        try await store.update(id) { old in
            var new = old ?? QueryCollection(id: self.id, file: FileClues(path: "/Users/ann/a.csv", columns: ["a"]), fileChanged: .distantPast)
            let known = new.query(named: name)
            new.set(SavedQuery(id: known?.id ?? UUID(), name: name, sql: sql, changed: Date(timeIntervalSince1970: second)))
            return new
        }
    }

    private func queries(_ store: QueryStore) async throws -> [String] {
        let (all, problems) = try await store.collections()
        #expect(problems.isEmpty)
        return all.flatMap(\.queries).map { "\($0.name): \($0.sql)" }
    }

    private var file: URL { cloud.appending(path: "\(id.uuidString).json") }

    @Test func queriesReachTheOtherDevice() async throws {
        let one = device("1"), two = device("2")
        try await set("q", "SELECT 1", on: one)
        #expect(try await queries(two) == [])
        #expect(await one.sync() == .current)
        #expect(await two.sync() == .current)
        #expect(try await queries(two) == ["q: SELECT 1"])
        let written = try Data(contentsOf: file)
        #expect(await two.sync() == .current)
        #expect(try Data(contentsOf: file) == written)
        try await two.update(id) { old in
            var new = try #require(old)
            new.queries.forEach { new.remove($0.id) }
            return new
        }
        #expect(await two.sync() == .current)
        #expect(await one.sync() == .current)
        #expect(try await queries(one) == [], "Deleted everywhere, because both devices know it")
    }

    @Test func workGoesOnWithoutICloud() async throws {
        let one = device("1"), two = device("2")
        isSignedIn.withLock { $0 = false }
        try await set("q", "SELECT 1", on: one)
        try await set("r", "SELECT 2", on: two)
        #expect(await one.sync() == .unavailable)
        #expect(try await queries(one) == ["q: SELECT 1"])
        isSignedIn.withLock { $0 = true }
        for store in [one, two, one] { #expect(await store.sync() == .current) }
        #expect(try await queries(one) == ["q: SELECT 1", "r: SELECT 2"])
        #expect(try await queries(two) == ["q: SELECT 1", "r: SELECT 2"])
    }

    @Test func bothVersionsOfAQueryStay() async throws {
        let one = device("1"), two = device("2")
        try await set("q", "old", on: one)
        for store in [one, two] { #expect(await store.sync() == .current) }
        try await set("q", "one", on: one, at: 5)
        try await set("q", "two", on: two, at: 9)
        for store in [one, two, one] { #expect(await store.sync() == .current) }
        #expect(try await queries(one) == ["q: two", "q (2): one"])
        #expect(try await queries(two) == ["q: two", "q (2): one"])
    }

    @Test func aConflictOfICloudIsMergedAndNothingCountsAsDeleted() async throws {
        let one = device("1")
        try await set("late", "never seen by the other device", on: one)
        #expect(await one.sync() == .current)
        // What another device wrote without a network.
        let theirs = device("3")
        try await set("theirs", "SELECT 3", on: theirs)
        try conflicts.add(Data(contentsOf: folder.appending(path: "3/\(id.uuidString).json")))
        #expect(await one.sync() == .current)
        #expect(conflicts.count == 0)
        #expect(try await queries(one) == ["late: never seen by the other device", "theirs: SELECT 3"])
        #expect(try String(contentsOf: file, encoding: .utf8).contains("SELECT 3"))
    }

    @Test func aFileThatIsGoneFromICloudIsWrittenAgain() async throws {
        let one = device("1")
        try await set("q", "SELECT 1", on: one)
        #expect(await one.sync() == .current)
        try FileManager.default.removeItem(at: file)
        #expect(await one.sync() == .current)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(try await queries(one) == ["q: SELECT 1"])
    }

    @Test(arguments: [
        #"{"format": 2, "something": "new"}"#,
        "damaged",
        #"{"format": 1}"#,
    ]) func filesThatCannotBeReadAreLeftAlone(content: String) async throws {
        let one = device("1")
        try await set("q", "SELECT 1", on: one)
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        try Data(content.utf8).write(to: file)
        guard case .failed = await one.sync() else { Issue.record("It says that something is wrong"); return }
        #expect(try String(contentsOf: file, encoding: .utf8) == content)
        #expect(try await queries(one) == ["q: SELECT 1"])
        let here = folder.appending(path: "1/\(id.uuidString).json")
        try Data(content.utf8).write(to: here)
        await #expect(throws: (any Error).self) { try await self.set("q", "SELECT 2", on: one) }
        #expect(try String(contentsOf: here, encoding: .utf8) == content)
        #expect(try await one.collections().problems.count == 1)
    }

    @Test func aFailedWriteIsReportedAndTriedAgain() async throws {
        let one = device("1")
        try await set("q", "SELECT 1", on: one)
        try Data().write(to: cloud) // a file where the folder should be
        guard case .failed = await one.sync() else { Issue.record("It says that something is wrong"); return }
        try FileManager.default.removeItem(at: cloud)
        #expect(await one.sync() == .current)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }
}
