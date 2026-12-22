#if os(macOS)
    @testable import DevData
    import DevDataCore
    import DevDataSQL
    import DevStyleKit
    import SwiftUI
    import Testing

    /// The SQL pane with real files.
    extension EditorTests {
        private func run(_ sql: String, _ editor: FileEditor) async {
            editor.sql.text = sql
            editor.sql.run()
            await editor.sql.settled()
        }

        @Test func sqlChangesOnlyAfterItsPreview() async throws {
            let (_, editor) = try await open()
            await run("SELECT b, count(*) AS n FROM data WHERE a > 1 GROUP BY b ORDER BY b DESC", editor)
            #expect(editor.sql.result?.columns == ["b", "n"] && editor.sql.result?.rowCount == 2 && editor.sql.status.hasPrefix("2 rows in"))
            #expect(editor.sql.result?.text(row: 0, column: 0) == "z" && editor.sql.preview == nil)

            await run("UPDATE data SET a = a * 10 WHERE a > 1", editor)
            #expect(editor.sql.preview?.proposal.list.count == 2 && editor.sql.preview?.typeChanges == 0)
            #expect(!editor.session.isDirty && editor.session.current.text(editor.row(1), column: 0) == "2", "A preview changes nothing")
            editor.sql.apply()
            #expect(editor.sql.preview == nil && editor.session.current.text(editor.row(1), column: 0) == "20")
            #expect(try disk() == old, "Only Save writes")
            #expect(await editor.save())
            #expect(try disk() == "a,b\r\n1,x\r\n20,\"two\r\nlines\"\r\n30,z\r\n")
            editor.undo()
            #expect(!editor.session.canUndo && editor.session.current.text(editor.row(2), column: 0) == "3", "One step")
        }

        @Test func aPreviewOfAnotherStateIsNotApplied() async throws {
            let (_, editor) = try await open()
            await run("DELETE FROM data", editor)
            #expect(editor.set(editor.row(0), column: 0, to: "7"))
            editor.sql.apply()
            #expect(editor.shownCount == 3 && editor.sql.problem?.contains("changed after this preview") == true)
        }

        @Test func sqlKeepsAFilterUpToDate() async throws {
            let (_, editor) = try await open()
            editor.setFilter(.init(pattern: "^[23]$", column: 0))
            await editor.filterSettled()
            await run("DELETE FROM data WHERE a <= 2", editor)
            #expect(editor.sql.preview?.proposal.list.count == 2, "Hidden rows count too")
            editor.sql.apply()
            await editor.filterSettled()
            #expect(editor.shownCount == 1 && editor.session.current.rowCount == 1 && editor.number(0) == 1)
        }

        @Test func sqlProblemsAndTheChoiceForNA() async throws {
            try write("a\nNA\n1\n")
            let (_, editor) = try await open()
            await run("SELECT missing FROM data", editor)
            #expect(editor.sql.problem?.hasPrefix("no such column: missing") == true)
            await run("SELECT a FROM data WHERE a = 'NA'", editor)
            #expect(editor.sql.problem == nil && editor.sql.result?.rowCount == 0 && editor.sql.status.contains("IS NULL"))
            editor.sql.setNAIsText(true)
            await run("SELECT a FROM data WHERE a = 'NA'", editor)
            #expect(editor.sql.result?.rowCount == 1)
            let (_, again) = try await open()
            #expect(again.sql.naIsText, "Remembered for this file")
            #expect(try disk() == "a\nNA\n1\n")
            await run("DELETE FROM data WHERE a = 5", editor)
            #expect(editor.sql.preview == nil && editor.sql.status == "No rows found.")
        }

        @Test func anEndlessStatementStops() async throws {
            let (_, editor) = try await open()
            editor.sql.text = "WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM n) SELECT max(x) FROM n"
            editor.sql.run()
            try await Task.sleep(for: .milliseconds(100))
            #expect(editor.sql.isRunning)
            editor.sql.cancel()
            await editor.sql.settled()
            #expect(!editor.sql.isRunning && editor.sql.status == "Cancelled")
        }

        /// The header lies over the table, so a table that starts at 0 hides its first row.
        @Test(arguments: [false, true]) func theFirstRowIsBelowTheHeader(showsSQL: Bool) async throws {
            let text = "a,b\n" + (1 ... 100).map { "\($0),x\n" }.joined()
            let editor = try FileEditor(testing: DataFile(bytes: Array(text.utf8), options: .init(kind: .csv)))
            editor.sql.isShown = showsSQL
            await run("SELECT * FROM data", editor)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let view = NSHostingView(rootView: EditorView(editor: editor, jump: nil, focusesFilter: 0).devStyle(AppStyle.store, requested: nil))
            window.contentView = view
            window.orderFront(nil)
            try await Task.sleep(for: .milliseconds(400))
            func tables(_ view: NSView) -> [NSTableView] { (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap(tables) }
            #expect(tables(view).count == (showsSQL ? 2 : 1))
            for table in tables(view) {
                let header = try #require(table.headerView), row = table.convert(table.rect(ofRow: 0), to: nil)
                #expect(row.maxY <= header.convert(header.bounds, to: nil).minY + 1.5 && row.minY > 0)
            }
        }
    }
#endif
