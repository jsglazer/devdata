#if os(iOS)
    @testable import DevData
    import DevDataCore
    import DevDataFiles
    import DevStyleKit
    import SwiftUI
    import Testing
    import UIKit

    /// The iPhone and iPad app with real files, always in a new temporary folder.
    @MainActor
    final class PhoneTests {
        private let folder = FileManager.default.temporaryDirectory.appending(path: "devdata-\(UUID().uuidString)")
        private let prompts = TestPrompts()
        private let theme = DSTheme.builtinDefault(.light)
        private let old = "a,b\r\n1,x\r\n2,\"two\r\nlines\"\r\n3,0.50\r\n"
        private let json = "{\"rows\": [{\"n\": 0.50, \"in\": {\"x\": 1e-5}}, // first\n {\"n\": 2, \"in\": {\"x\": null}}]}\n"
        private var file: URL { folder.appending(path: "data.csv") }
        private var copies: URL { folder.appending(path: "Documents/Conflict Copies") }
        private var storage: AppFolders { AppFolders(folder.appending(path: "App"), conflictCopies: copies) }

        init() throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try write(old)
        }

        deinit { try? FileManager.default.removeItem(at: folder) }

        private func write(_ text: String, to name: String = "data.csv") throws { try Data(text.utf8).write(to: folder.appending(path: name)) }
        private func disk(_ name: String = "data.csv") throws -> String { try String(contentsOf: folder.appending(path: name), encoding: .utf8) }

        private func settle(_ model: ViewerModel, until isDone: (ViewerModel) -> Bool = { _ in true }) async throws {
            for _ in 0 ..< 2000 {
                if case .loading = model.state {} else if isDone(model) { return }
                try await Task.sleep(for: .milliseconds(5))
            }
        }

        private func open(_ name: String = "data.csv") async throws -> ViewerModel {
            let model = ViewerModel(surroundings: .init(storage: storage, now: { Date(timeIntervalSince1970: 1_800_000_000) }), prompts: prompts)
            model.open(folder.appending(path: name))
            try await settle(model)
            return model
        }

        private func type(_ text: String, _ typing: ValueTyping) -> Bool { typing.text = text; return typing.commit() }

        // MARK: One value

        @Test func oneCellIsChangedAndEverythingElseStays() async throws {
            let editor = try #require(await open().editor)
            #expect(type("new", ValueTyping(editor, line: 0, column: 1)))
            await editor.keepingSettled()
            #expect(try disk() == old, "Nothing is written before Save")
            #expect(await editor.save())
            #expect(try disk() == old.replacing("1,x", with: "1,new"))
            #expect(try editor.backups.versions().count == 1)
            editor.undo()
            #expect(await editor.save())
            #expect(try disk() == old)
        }

        @Test func aFilteredRowIsTheRightOne() async throws {
            let editor = try #require(await open().editor)
            editor.setFilter(.init(pattern: "^3$", column: 0))
            await editor.filterSettled()
            let typing = ValueTyping(editor, line: 0, column: 1)
            #expect(typing.title == "b · Row 3" && typing.start == "0.50")
            // The rows on screen change while the value is open.
            editor.setFilter(.init())
            #expect(type("7", typing))
            #expect(await editor.save())
            #expect(try disk() == old.replacing("0.50", with: "7"))
        }

        @Test func aRefusedValueStaysOpenAndSaysWhy() async throws {
            try write(json, to: "data.jsonc")
            let editor = try #require(await open("data.jsonc").editor), sheet = ValueSheet()
            let typing = ValueTyping(editor, line: 0, column: 0)
            sheet.open = typing
            typing.text = "abc"
            #expect(!sheet.finish() && sheet.open === typing)
            #expect(typing.problem?.contains("is not a number") == true && editor.message == nil && !editor.isDirty)
            typing.text = "0.5"
            #expect(sheet.finish() && sheet.open == nil)
            #expect(await editor.save())
            #expect(try disk("data.jsonc") == json.replacing("0.50", with: "0.5"))
        }

        @Test func anObjectInACellLeadsToTheTree() async throws {
            try write(json, to: "data.jsonc")
            let editor = try #require(await open("data.jsonc").editor)
            let typing = ValueTyping(editor, line: 0, column: 1), node = try #require(typing.container)
            #expect(typing.refusal != nil && !type("{}", typing) == false && !editor.isDirty)
            editor.show(tree: true, at: node)
            #expect(editor.showsTree && editor.treeJump?.node == node)
        }

        @Test func theTextViewDoesNotChangeWhatIsNotTyped() {
            var text = "one\r\ntwo \"three\"\u{2028}--"
            let start = text, view = FocusingTextView()
            let coordinator = ExactTextView.Coordinator(Binding { text } set: { text = $0 })
            view.typesExactly()
            coordinator.show(text, in: view)
            view.insertText("x")
            coordinator.textViewDidChange(view)
            #expect(text != start)
            view.deleteBackward()
            coordinator.textViewDidChange(view)
            #expect(text.utf8.elementsEqual(start.utf8))
            #expect(view.smartQuotesType == .no && view.smartDashesType == .no && view.autocorrectionType == .no)
        }

        // MARK: Table and tree

        private func inWindow(_ view: UIView) throws -> UIWindow {
            let window = try UIWindow(windowScene: #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
            window.addSubview(view)
            view.frame = window.bounds
            window.isHidden = false
            view.layoutIfNeeded()
            return window
        }

        @Test func aTapFindsItsCellAlsoAfterScrolling() async throws {
            let names = (0 ..< 12).map { "c\($0)" }.joined(separator: ",")
            try write(names + "\n" + (0 ..< 50).map { row in (0 ..< 12).map { "\(row).\($0)" }.joined(separator: ",") }.joined(separator: "\n"))
            let editor = try #require(await open().editor), view = GridScrollView()
            let window = try inWindow(view)
            defer { window.isHidden = true }
            view.show(GridRows(editor), theme: theme)
            view.layoutIfNeeded()
            var tapped: [[Int]] = []
            view.use = { tapped.append([$0, $1]) }
            let height = view.rows.contentSize.height / 50
            func tap(_ x: CGFloat, row: Int) { view.tap(at: CGPoint(x: view.rows.contentOffset.x + x, y: (CGFloat(row) + 0.5) * height)) }
            tap(GridMetrics.numberWidth + 10, row: 0)
            tap(GridMetrics.numberWidth + GridMetrics.columnWidth + 10, row: 3)
            tap(10, row: 1)
            view.rows.contentOffset.x = GridMetrics.columnWidth * 4
            view.rows.layoutIfNeeded()
            tap(GridMetrics.numberWidth + 10, row: 2)
            tap(10, row: 2)
            #expect(tapped == [[0, 0], [3, 1], [2, 4]], "The row number does not open anything")
        }

        @Test func theTreeOpensAndGivesItsValues() async throws {
            try write(json, to: "data.jsonc")
            let editor = try #require(await open("data.jsonc").editor), view = TreeScrollView()
            let window = try inWindow(view)
            defer { window.isHidden = true }
            func names() -> [String] { view.tree.map { tree in (0 ..< tree.lineCount).map { tree[$0].name } } ?? [] }
            view.show(editor, theme: theme, jump: nil)
            #expect(names() == ["", "rows"])
            view.tap(1)
            view.tap(2)
            #expect(names() == ["", "rows", "1", "n", "in", "2"])
            var used: [(TreeNode, String)] = []
            view.use = { used.append(($0, $1)) }
            view.tap(4)
            view.tap(5)
            #expect(used.map(\.1) == ["x"] && names().count == 7)
            #expect(type("2e-5", ValueTyping(editor, node: used[0].0, name: "x")))
            view.show(editor, theme: theme, jump: nil)
            view.lines.layoutIfNeeded()
            #expect(view.lines.numberOfItems(inSection: 0) == 7)
            #expect(view.lines.visibleCells.contains { $0.accessibilityLabel == "x: 2e-5" })
            view.tap(1)
            #expect(names() == ["", "rows"])
            #expect(await editor.save())
            #expect(try disk("data.jsonc") == json.replacing("1e-5", with: "2e-5"), "The comment stays")
        }

        // MARK: SQL

        private func run(_ sql: String, _ model: SQLModel) async { model.text = sql; model.run(); await model.settled() }

        @Test func onlySelectWorks() async throws {
            let editor = try #require(await open().editor), model = editor.sql
            await run("SELECT a, b FROM data WHERE b = 0.5", model)
            #expect(model.result?.rowCount == 1 && model.result?.text(row: 0, column: 1) == "0.50" && model.problem == nil)
            for sql in [
                "UPDATE data SET b = 1",
                "DELETE FROM data",
                "WITH x AS (SELECT 1) DELETE FROM data",
                "DROP TABLE data",
                "INSERT INTO data VALUES (1, 2)",
            ] {
                await run(sql, model)
                #expect(model.problem?.contains("Only SELECT") == true, "\(sql): \(model.problem ?? "no problem")")
            }
            #expect(!editor.isDirty && !editor.session.canUndo)
            #expect(try disk() == old)
        }

        @Test func aSavedQueryRunsAndASavedChangeIsRefused() async throws {
            let editor = try #require(await open().editor), model = editor.sql
            await model.queries.load()
            model.text = "SELECT count(*) FROM data"
            await model.save(as: "count")
            model.text = "DELETE FROM data"
            await model.save(as: "from the Mac")
            let second = try #require(await open().editor), again = second.sql
            await again.queries.load()
            #expect(again.queries.queries.map(\.name) == ["count", "from the Mac"])
            again.use(again.queries.queries[0])
            await again.settled()
            #expect(again.result?.text(row: 0, column: 0) == "3")
            again.use(again.queries.queries[1])
            await again.settled()
            #expect(again.problem?.contains("Only SELECT") == true && !second.isDirty)
        }

        // MARK: Safety

        @Test func aConflictAsksAndTheOtherVersionCanBeFound() async throws {
            let model = try await open(), editor = try #require(model.editor)
            #expect(type("mine", ValueTyping(editor, line: 0, column: 1)))
            try write("a,b\r\n9,theirs\r\n")
            #expect(await !editor.save())
            #expect(prompts.asked == ["changed"] && editor.isDirty)
            #expect(try disk() == "a,b\r\n9,theirs\r\n")
            prompts.conflict = .mine
            #expect(await editor.save())
            #expect(try disk() == old.replacing("1,x", with: "1,mine"))
            #expect(editor.message?.contains("in the folder of the file") == true)
        }

        @Test func aCopyThatCannotBeBesideTheFileIsInDocuments() throws {
            // As with a file from another app, whose folder is closed.
            let store = storage.conflictCopies(of: URL(filePath: "/System/data.csv"))
            let copy = try URL(filePath: store.add(Array("x".utf8), of: "data.csv", at: Date(timeIntervalSince1970: 0)))
            #expect(copy.deletingLastPathComponent().resolvingSymlinksInPath().path == copies.resolvingSymlinksInPath().path)
            #expect(Device.place(of: copy, besides: file).contains("DevData > Conflict Copies"))
        }

        @Test func unsavedChangesAreThereAfterTheAppWasEnded() async throws {
            let editor = try #require(await open().editor)
            #expect(type("kept", ValueTyping(editor, line: 0, column: 1)))
            await editor.keepingSettled()
            #expect(try storage.filesWithUnsavedChanges().map(\.lastPathComponent) == ["data.csv"])
            let model = try await open()
            guard case .unsavedChanges = model.state else { Issue.record("\(model.state)"); return }
            model.continueUnsavedChanges(of: file)
            try await settle(model)
            #expect(try #require(model.editor).isDirty)
            #expect(await model.editor?.save() == true)
            #expect(try disk() == old.replacing("1,x", with: "1,kept"))
        }

        // MARK: Links and drawings

        private func link(_ url: URL) throws -> URL {
            var parts = URLComponents()
            (parts.scheme, parts.host, parts.queryItems) = ("devdata", "open", [URLQueryItem(name: "file", value: url.path)])
            return try #require(parts.url)
        }

        @Test func aLinkOpensAFileAndNeverLosesChanges() async throws {
            try write("c\n5\n", to: "other.csv")
            let other = folder.appending(path: "other.csv"), model = try await open(), editor = try #require(model.editor)
            #expect(type("mine", ValueTyping(editor, line: 0, column: 1)))
            try model.receive(link: link(file))
            #expect(model.editor === editor && prompts.asked.isEmpty, "It is open already")
            try model.receive(link: link(other))
            try await settle(model) { [prompts] _ in !prompts.asked.isEmpty }
            #expect(model.editor === editor && editor.isDirty && prompts.asked == ["closing"])
            try model.receive(link: #require(URL(string: "devdata://run?sql=DELETE")))
            #expect(editor.message?.contains("does not know this link") == true)
            prompts.closing = .save
            try model.receive(link: link(other))
            try await settle(model) { $0.document?.name == "other.csv" }
            #expect(model.document?.name == "other.csv")
            #expect(try disk() == old.replacing("1,x", with: "1,mine"))
        }

        @Test func aLinkWithoutAccessAsksForTheFolder() async throws {
            let missing = URL(filePath: "/no such folder/data.csv"), model = ViewerModel(
                surroundings: .init(storage: storage, now: { Date(timeIntervalSince1970: 0) }), prompts: prompts,
            )
            try model.receive(link: link(missing))
            try await settle(model)
            guard case let .failed(message) = model.state else { Issue.record("\(model.state)"); return }
            #expect(prompts.asked == ["folder of data.csv"] && message.contains("no access"))
        }

        @Test func aDrawingIsShownAndItsFileOpens() async throws {
            let drawing = #"""
            {"format": "devdraw", "version": 1, "pages": [{"id": "p", "objects": []}], "data": [{"alias": "d", "path": "data.csv", "queries": []}]}
            """#
            try write(drawing, to: "Plan.devdraw")
            let editor = try #require(await open("Plan.devdraw").drawing), linked = try #require(editor.data.files.first)
            #expect(try await editor.location(of: linked).lastPathComponent == "data.csv")
            #expect(try disk("Plan.devdraw") == drawing)
        }
    }
#endif
