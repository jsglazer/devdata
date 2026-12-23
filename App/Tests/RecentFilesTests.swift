#if os(macOS)
    import AppKit
    @testable import DevData
    import DevDataCore
    import DevStyleKit
    import Testing

    /// The list of recent files, the Close item and the header row.
    extension EditorTests {
        private var recentList: URL { folder.appending(path: "App/Recent Files.plist") }

        /// A bookmark that is only the path, except for files that were moved or are gone.
        private func bookmarks(moved: [String: String] = [:]) -> FolderAccess.Bookmarks {
            .init(make: { Data($0.path.utf8) }, resolve: { data in
                let path = String(bytes: data, encoding: .utf8) ?? ""
                let new = moved[path] ?? path
                guard !new.isEmpty else { throw CocoaError(.fileNoSuchFile) }
                return (URL(filePath: new), false)
            })
        }

        @Test func recentFilesAreThereAfterARestart() {
            let first = RecentFiles(recentList, bookmarks: bookmarks())
            #expect(first.urls.isEmpty)
            for number in 1 ... 25 { first.add(URL(filePath: "/x/\(number).csv")) }
            first.add(URL(filePath: "/x/10.csv"))
            let names = (["10"] + (6 ... 25).reversed().map(String.init).filter { $0 != "10" }).map { $0 + ".csv" }
            #expect(names.count == 20)
            let second = RecentFiles(recentList, bookmarks: bookmarks())
            #expect(second.urls.map(\.lastPathComponent) == names, "The newest 20, each once")
        }

        @Test func aMovedRecentFileIsFoundAndAMissingOneIsNot() {
            let old = URL(filePath: "/x/old.csv"), gone = URL(filePath: "/x/gone.csv")
            let recent = RecentFiles(recentList, bookmarks: bookmarks(moved: ["/x/old.csv": "/y/new.csv", "/x/gone.csv": ""]))
            recent.add(old)
            recent.add(gone)
            #expect(recent.file(gone) == nil && recent.urls == [gone, old], "It can be on a disk that is not connected")
            #expect(recent.file(old)?.path == "/y/new.csv" && recent.urls == [gone])
        }

        /// With the real bookmarks of macOS.
        @Test func aRecentFileOpensWithARealBookmark() throws {
            RecentFiles(recentList).add(file)
            let again = RecentFiles(recentList)
            let found = try #require(again.urls.first.flatMap(again.file))
            #expect(found.resolvingSymlinksInPath() == file.resolvingSymlinksInPath())
            #expect(try Data(contentsOf: found) == Data(old.utf8))
        }

        @Test func commandWIsInTheMenuOnce() throws {
            func items(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) } }
            let found = try items(#require(NSApp.mainMenu)).filter { $0.keyEquivalent == "w" && $0.keyEquivalentModifierMask == .command }
            #expect(found.map(\.title) == ["Close"])
        }

        @Test func closingATabLeavesTheOthersOpen() async throws {
            let windows = (0 ..< 2).map { _ in
                let window = NSWindow(
                    contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled, .closable], backing: .buffered, defer: false,
                )
                window.isReleasedWhenClosed = false
                return window
            }
            defer { windows.forEach { $0.close() } }
            windows[0].makeKeyAndOrderFront(nil)
            windows[0].addTabbedWindow(windows[1], ordered: .above)
            windows[1].makeKeyAndOrderFront(nil)
            // What the Close item does. Command-W itself needs the app in front, which a test run cannot count on.
            windows[1].performClose(nil)
            for _ in 0 ..< 200 where windows[1].isVisible { try await Task.sleep(for: .milliseconds(5)) }
            #expect(!windows[1].isVisible && OpenWindows.isOpen(windows[0]))
        }

        @Test(arguments: [DSAppearance.light, .dark]) func theHeaderRowHasItsOwnColour(_ appearance: DSAppearance) async throws {
            let (_, editor) = try await open()
            let controller = GridController(), theme = DSTheme.builtinDefault(appearance)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = controller.scrollView
            controller.show(editor, theme: theme, jump: nil)
            window.contentView?.layoutSubtreeIfNeeded()
            let header = try #require(controller.table.headerView as? TableHeader)
            let image = try #require(header.bitmapImageRepForCachingDisplay(in: header.bounds))
            header.cacheDisplay(in: header.bounds, to: image)
            // Right of the last column.
            let color = try #require(image.colorAt(x: image.pixelsWide - 8, y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB))
            for other in ["bg", "panel"] {
                let other = try #require(theme.platformColor(other).usingColorSpace(.sRGB))
                let difference = abs(color.redComponent - other.redComponent) + abs(color.greenComponent - other.greenComponent)
                    + abs(color.blueComponent - other.blueComponent)
                #expect(difference > 0.08)
            }
            // For looking at.
            let view = controller.scrollView, whole = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: whole)
            try Attachment.record(Array(#require(whole.representation(using: .png, properties: [:]))), named: "header-\(appearance).png")
        }
    }
#endif
