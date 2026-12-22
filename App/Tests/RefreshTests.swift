#if os(macOS)
    import AppKit
    @testable import DevData
    import DevDataCore
    import DevDataSQL
    import Testing

    /// Reading the file again, the history, and windows.
    extension EditorTests {
        private func run(_ sql: String, _ editor: FileEditor) async {
            editor.sql.text = sql
            editor.sql.run()
            await editor.sql.settled()
        }

        @Test func onlyExecutedStatementsAreInTheHistory() async throws {
            let (model, editor) = try await open()
            await run("SELECT a\n  FROM data", editor)
            await run("SELECT wrong FROM data", editor)
            await run("DROP TABLE data", editor)
            await run("UPDATE data SET a = 5 WHERE a = 1", editor)
            #expect(model.history.map(\.statement) == ["SELECT a\n  FROM data"], "A preview is not a change yet")
            editor.sql.preview = nil
            await run("DELETE FROM data WHERE a = 1", editor)
            // What was run counts, not what is typed now.
            editor.sql.text = "something else"
            editor.sql.apply()
            await run("DELETE FROM data WHERE a = 99", editor)
            #expect(model.history.map(\.outcome) == ["3 rows", "1 change", "no changes"])
            #expect(model.history.map(\.statement).last == "DELETE FROM data WHERE a = 99" && model.history[1].statement == "DELETE FROM data WHERE a = 1")
            #expect(model.history[0].line.wholeMatch(of: /\d\d-\d\d \d\d:\d\d:\d\d SELECT a FROM data — 3 rows/) != nil)
        }

        @Test func refreshShowsTheNewFileAndKeepsTheFilterAndTheSQLPane() async throws {
            let (model, editor) = try await open()
            editor.setFilter(.init(pattern: "^z$", column: 1, ignoresCase: false))
            await editor.filterSettled()
            editor.sql.isShown = true
            await run("SELECT a FROM data", editor)
            // The column is in another place now.
            try write("new,a,b\n1,1,z\n2,2,y\n3,3,z\n")
            await model.refresh(editor)
            try await settle(model)
            let fresh = try #require(model.editor)
            await fresh.filterSettled()
            #expect(fresh !== editor && fresh.session.current.rowCount == 3 && fresh.shownCount == 2)
            #expect(fresh.filter == .init(pattern: "^z$", column: 2, ignoresCase: false))
            #expect(fresh.sql.isShown && fresh.sql.text == "SELECT a FROM data" && fresh.sql.result?.rowCount == 3 && model.history.count == 1)

            try write("new,a\n1,1\n")
            await model.refresh(fresh)
            try await settle(model)
            #expect(model.editor?.isFiltered == false && model.editor?.message?.contains("“b” is gone") == true)
        }

        @Test func refreshNeverLosesUnsavedChanges() async throws {
            let (model, editor) = try await open()
            editor.setFilter(.init(pattern: "^z$", column: 1))
            await editor.filterSettled()
            #expect(editor.set(editor.row(0), column: 1, to: "other"))
            await model.refresh(editor)
            await editor.filterSettled()
            #expect(model.editor === editor && editor.session.isDirty && editor.message == nil)
            #expect(editor.shownCount == 0, "The filter looks at the values as they are now")
            try write("a,b\n9,9\n")
            await model.refresh(editor)
            #expect(model.editor === editor && editor.session.isDirty && editor.message?.contains("Nothing was refreshed") == true)
            try FileManager.default.removeItem(at: file)
            await model.refresh(editor)
            #expect(model.editor === editor && editor.message?.contains("no longer there") == true)
        }

        @Test func refreshWorksAgainAfterABrokenFileWasRepaired() async throws {
            let (model, editor) = try await open()
            editor.setFilter(.init(pattern: "z"))
            try write("a,b\n\"1")
            await model.refresh(editor)
            try await settle(model)
            guard case .failed = model.state else { Issue.record("Opened a broken file"); return }
            try write(old)
            #expect(model.refresh())
            try await settle(model)
            #expect(model.editor?.filter.pattern == "z")
        }

        /// macOS ignores the shortcut of a grey item, and SwiftUI does not bring items up to date before a menu is opened.
        @Test func itemsWithAShortcutAreNeverGrey() throws {
            let items = (NSApp.mainMenu?.items ?? []).compactMap(\.submenu).flatMap(\.items)
            for title in ["Save", "Refresh", "Review Changes…", "Add Row", "Show SQL", "Filter…"] {
                let item = try #require(items.first { $0.title == title }, "\(title)")
                #expect(item.isEnabled && !item.keyEquivalent.isEmpty, "\(title)")
            }
        }

        /// Otherwise a file in a hidden tab would be opened a second time.
        @Test func aFileInAHiddenTabIsStillOpen() async throws {
            let (model, _) = try await open()
            let windows = (0 ..< 2).map { _ in
                let window = NSWindow(
                    contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                    styleMask: [.titled, .closable],
                    backing: .buffered,
                    defer: false,
                )
                window.isReleasedWhenClosed = false
                return window
            }
            OpenWindows.add(model, windows[0])
            windows[0].orderFront(nil)
            windows[0].addTabbedWindow(windows[1], ordered: .above)
            windows[1].makeKeyAndOrderFront(nil)
            #expect(windows[0].tabGroup?.windows.count == 2 && windows[0].tabGroup?.selectedWindow === windows[1])
            #expect(OpenWindows.model(showing: file) === model, "visible \(windows[0].isVisible)")
            windows[0].close()
            #expect(OpenWindows.model(showing: file) == nil)
            windows[1].close()
        }
    }
#endif
