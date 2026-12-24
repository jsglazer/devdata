#if os(macOS)
    @testable import DevData
    import DevDataCore
    import DevDataDrawings
    import DevDataFiles
    import Foundation
    import Testing

    /// Drawings on the Mac, with real files in a new temporary folder.
    @MainActor
    final class DrawingEditorTests {
        private let folder = FileManager.default.temporaryDirectory.appending(path: "devdata-\(UUID().uuidString)")
        private let prompts = TestPrompts()
        private var file: URL { folder.appending(path: "plan.devdraw") }
        private let old = """
        {
          "format": "devdraw", "version": 1, "mine": 1.0,
          "data": [
            {"alias": "a", "path": "data.csv", "queries": [
              {"name": "q", "query": "x"}
            ], "values": {
              "q": "1"
            }}
          ],
          "pages": [{"id": "p", "objects": []}]
        }

        """

        init() throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try write(old)
            try Data("x,y\n1,5\n2,6\n".utf8).write(to: folder.appending(path: "data.csv"))
        }

        deinit { try? FileManager.default.removeItem(at: folder) }

        private func write(_ text: String) throws { try Data(text.utf8).write(to: file) }
        private func disk() throws -> String { try String(contentsOf: file, encoding: .utf8) }

        private func settle(_ model: ViewerModel) async throws {
            for _ in 0 ..< 2000 { if case .loading = model.state { try await Task.sleep(for: .milliseconds(5)) } }
        }

        private func open() async throws -> (model: ViewerModel, editor: DrawingEditor) {
            let model = ViewerModel(
                surroundings: .init(storage: AppFolders(folder.appending(path: "App")), now: { Date(timeIntervalSince1970: 1_800_000_000) }), prompts: prompts,
            )
            model.open(file)
            try await settle(model)
            return try (model, #require(model.drawing))
        }

        private func edit(_ editor: DrawingEditor, _ text: String) async throws {
            let source = try await editor.source(of: editor.data.files[0])
            #expect(editor.set(.init(name: "q", table: "", text: text), in: "a", replacing: "q", source: source))
        }

        @Test func anEditIsWrittenOnlyOnSaveAndWithABackup() async throws {
            let (model, editor) = try await open()
            try await edit(editor, "y WHERE x > 1")
            await editor.keepingSettled()
            #expect(try disk() == old && editor.isDirty && model.document === editor)
            #expect(editor.session.savedData.changes(to: editor.data).map(\.part) == ["Query", "Stored result"])
            #expect(await editor.save())
            #expect(try disk() == old.replacingOccurrences(of: #""query": "x""#, with: #""query": "y WHERE x > 1""#)
                .replacingOccurrences(of: #""q": "1""#, with: #""q": "6""#))
            let versions = try editor.backups.versions()
            #expect(try versions.map { try editor.backups.contents(of: $0) } == [Array(old.utf8)] && !editor.isDirty)
            editor.undo()
            #expect(editor.isDirty)
            #expect(await editor.save())
            #expect(try disk() == old)
        }

        @Test func aRefusedEditTellsWhy() async throws {
            let (_, editor) = try await open()
            #expect(!editor.set(.init(name: "q", table: "", text: "x WHERE"), in: "a", replacing: "q", source: nil))
            #expect(editor.message != nil && !editor.isDirty)
        }

        @Test func aChangeInDevDrawIsAConflict() async throws {
            let (model, editor) = try await open()
            try await edit(editor, "y")
            let theirs = old.replacingOccurrences(of: "\"mine\": 1.0", with: "\"mine\": 2.0")
            try write(theirs)
            #expect(await !editor.save())
            #expect(try prompts.asked == ["changed"] && disk() == theirs)
            prompts.conflict = .other
            #expect(await !editor.save())
            try await settle(model)
            let again = try #require(model.drawing), copy = try #require(again.copy)
            #expect(again !== editor && !again.isDirty)
            #expect(try String(contentsOf: copy, encoding: .utf8).contains(#""query": "y""#) && disk() == theirs)
        }

        @Test func unsavedChangesSurviveACrash() async throws {
            let (_, editor) = try await open()
            editor.removeQuery("q", in: "a")
            await editor.keepingSettled()
            let (model, _) = try await openAfterCrash()
            model.continueUnsavedChanges(of: file)
            try await settle(model)
            let recovered = try #require(model.drawing)
            #expect(recovered.isDirty && recovered.data.files[0].queries.isEmpty)
            #expect(await recovered.save())
            #expect(try !disk().contains("\"q\""))
        }

        private func openAfterCrash() async throws -> (ViewerModel, Void) {
            let model = ViewerModel(
                surroundings: .init(storage: AppFolders(folder.appending(path: "App")), now: { Date(timeIntervalSince1970: 1_800_000_000) }), prompts: prompts,
            )
            model.open(file)
            try await settle(model)
            #expect(model.drawing == nil, "The kept changes are offered first")
            return (model, ())
        }

        @Test func refreshShowsWhatDevDrawWrote() async throws {
            let (model, editor) = try await open()
            try write(old.replacingOccurrences(of: #""q": "1""#, with: #""q": "7""#))
            await model.refresh(editor)
            try await settle(model)
            #expect(model.drawing?.data.files[0].queries[0].result == "7")
        }

        @Test func aLinkedFileThatIsMissingIsSaidSo() async throws {
            let (_, editor) = try await open()
            try FileManager.default.removeItem(at: folder.appending(path: "data.csv"))
            await #expect(throws: (any Error).self) { try await editor.source(of: editor.data.files[0]) }
            #expect(prompts.asked.isEmpty, "The folder can be read, so it is not asked for")
        }
    }

    /// Access to folders, with bookmarks that are only the path.
    @MainActor
    final class FolderAccessTests {
        private let folder = FileManager.default.temporaryDirectory.appending(path: "devdata-\(UUID().uuidString)")
        private let prompts = TestPrompts()
        private var list: URL { folder.appending(path: "App/Allowed Folders.plist") }

        deinit { try? FileManager.default.removeItem(at: folder) }

        /// Nothing can be read until a folder was picked or its bookmark was used.
        private func access() -> FolderAccess {
            final class Open: @unchecked Sendable { var folders: [String] = [] }
            let open = Open()
            return FolderAccess(list, bookmarks: .init(
                make: { open.folders.append($0.path); return Data($0.path.utf8) },
                resolve: { let url = URL(filePath: String(bytes: $0, encoding: .utf8) ?? ""); open.folders.append(url.path); return (url, false) },
            )) { file in open.folders.contains { file.path == $0 || file.path.hasPrefix($0 + "/") } }
        }

        @Test func aFolderIsAskedForOnce() async throws {
            let data = folder.appending(path: "data"), file = data.appending(path: "sub/a.csv")
            prompts.chosenFolder = data
            let first = access()
            try await first.reach(file, asking: prompts)
            try await first.reach(data.appending(path: "b.csv"), asking: prompts)
            // After a restart as well.
            try await access().reach(file, asking: prompts)
            #expect(prompts.asked == ["folder of a.csv"])
            #expect(try !access().reaches(folder.appending(path: "database/c.csv")), "A longer name is another folder")
        }

        @Test func aDamagedListIsSetAsideAndAskedForAgain() async throws {
            let data = folder.appending(path: "data"), damaged = Data("not a list".utf8), app = list.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
            try damaged.write(to: list)
            prompts.chosenFolder = data
            try await access().reach(data.appending(path: "a.csv"), asking: prompts)
            try await access().reach(data.appending(path: "a.csv"), asking: prompts)
            #expect(prompts.asked == ["folder of a.csv"])
            let aside = try FileManager.default.contentsOfDirectory(at: app, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.contains("damaged") }
            #expect(try aside.map { try Data(contentsOf: $0) } == [damaged])
        }

        @Test func anotherFolderOrNoneIsAProblem() async {
            let file = folder.appending(path: "data/a.csv"), access = access()
            await #expect(throws: FolderAccess.Problem.self) { try await access.reach(file, asking: prompts) }
            prompts.chosenFolder = folder.appending(path: "other")
            await #expect(throws: FolderAccess.Problem.self) { try await access.reach(file, asking: prompts) }
            #expect(!FileManager.default.fileExists(atPath: list.path))
        }
    }
#endif
