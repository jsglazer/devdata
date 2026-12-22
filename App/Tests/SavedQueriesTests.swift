#if os(macOS)
    @testable import DevData
    import DevDataCore
    import DevDataFiles
    import Foundation
    import Testing

    /// Saved queries in the SQL pane, in a new temporary folder and without iCloud.
    @MainActor
    final class SavedQueriesTests {
        private let folder = FileManager.default.temporaryDirectory.appending(path: "devdata-\(UUID().uuidString)")
        private let surroundings: EditorSurroundings

        init() throws {
            surroundings = .init(storage: AppFolders(folder.appending(path: "App")), now: { Date(timeIntervalSince1970: 1_800_000_000) })
            for name in ["one", "two", "three"] { try FileManager.default.createDirectory(at: folder.appending(path: name), withIntermediateDirectories: true) }
        }

        deinit { try? FileManager.default.removeItem(at: folder) }

        private func open(_ path: String, _ text: String = "a,b\n1,x\n2,y\n") async throws -> FileEditor {
            let url = folder.appending(path: path)
            try Data(text.utf8).write(to: url)
            let model = ViewerModel(surroundings: surroundings, prompts: TestPrompts())
            model.open(url)
            for _ in 0 ..< 2000 { if case .loading = model.state { try await Task.sleep(for: .milliseconds(5)) } }
            let editor = try #require(model.editor)
            await editor.sql.queries.load()
            return editor
        }

        private func settle(_ model: SQLModel) async throws { for _ in 0 ..< 2000 where model.isRunning { try await Task.sleep(for: .milliseconds(5)) } }

        @Test func aQueryIsSavedReplacedRenamedAndDeleted() async throws {
            let model = try await open("one/data.csv").sql, queries = model.queries
            model.text = "SELECT a FROM data"
            await model.save(as: " first ")
            model.text = "SELECT b FROM data"
            await model.save(as: "second")
            await model.save(as: "first")
            #expect(queries.queries.map(\.name) == ["first", "second"] && queries.queries.map(\.sql) == ["SELECT b FROM data", "SELECT b FROM data"])
            #expect(queries.problem == nil && queries.cloud == .unavailable)
            #expect(await !queries.rename(queries.queries[0], to: "second"))
            #expect(await queries.rename(queries.queries[0], to: "third"))
            await queries.delete(queries.queries.first { $0.name == "second" } ?? queries.queries[0])
            #expect(try await open("one/data.csv").sql.queries.queries.map(\.name) == ["third"], "Also after opening the file again")
        }

        @Test func aSavedChangeShowsItsPreviewFirst() async throws {
            let editor = try await open("one/data.csv"), model = editor.sql
            model.text = "UPDATE data SET b = 'z' WHERE a = 2"
            await model.save(as: "change")
            let query = try #require(model.queries.queries.first)
            model.text = ""
            model.use(query)
            try await settle(model)
            #expect(model.preview != nil && !editor.isDirty && model.text == query.sql && model.usedName == "change")
        }

        @Test func aFileThatMayFitIsAskedAboutAndTheAnswerIsKept() async throws {
            for name in ["one", "two"] {
                let model = try await open("\(name)/data.csv").sql
                await model.queries.attachNone()
                model.text = "SELECT '\(name)'"
                await model.save(as: name)
            }
            let third = try await open("three/data.csv").sql.queries
            #expect(third.attached == nil && third.candidates.count == 2 && third.queries.isEmpty)
            let one = try #require(third.candidates.first { $0.queries.first?.name == "one" })
            await third.attach(one.id)
            #expect(third.queries.map(\.name) == ["one"] && third.candidates.isEmpty)
            #expect(try await open("three/data.csv").sql.queries.queries.map(\.name) == ["one"])
            #expect(try await open("one/data.csv").sql.queries.queries.map(\.name) == ["one"])
            #expect(try await open("two/data.csv").sql.queries.queries.map(\.name) == ["two"])
        }

        @Test func noneOfThemStaysNone() async throws {
            let first = try await open("one/data.csv").sql
            first.text = "SELECT 1"
            await first.save(as: "q")
            let id = first.queries.attached?.id
            let second = try await open("two/data.csv", "c,d\n1,2\n").sql
            await second.queries.attachNone()
            #expect(second.queries.attached == nil && second.queries.candidates.isEmpty)
            second.text = "SELECT 2"
            await second.save(as: "q")
            #expect(second.queries.attached != nil && second.queries.attached?.id != id && second.queries.queries.map(\.sql) == ["SELECT 2"])
            #expect(try await open("one/data.csv").sql.queries.queries.map(\.sql) == ["SELECT 1"])
        }

        @Test func theChoiceAboutNAAndTheQueriesAreKeptTogether() async throws {
            let editor = try await open("one/data.csv"), model = editor.sql
            await model.save(as: "q")
            model.setNAIsText(true)
            let settings = try surroundings.storage.settings(of: folder.appending(path: "one/data.csv"))
            #expect(settings.naIsText && settings.queries == model.queries.attached?.id && settings.queries != nil)
        }

        @Test func aQueryIsCopiedForDevDrawOnlyIfItFits() async throws {
            let editor = try await open("one/data.csv"), model = editor.sql
            var copied: [String] = []
            model.copyText = { copied.append($0) }
            model.text = "SELECT b FROM data WHERE a > 1"
            model.copyAsDevDrawQuery()
            try await settle(model)
            #expect(copied == ["b WHERE a > 1"] && model.status.contains("same 1 cell") && model.problem == nil)
            model.text = "SELECT count(*) FROM data"
            model.copyAsDevDrawQuery()
            try await settle(model)
            #expect(copied.count == 1 && model.problem?.contains("functions") == true)
        }
    }
#endif
