#if os(macOS)
    import AppKit
    import DevDataFiles
    import os

    /// The files opened last, with the permission to open them again. DevData keeps its own list, because the one of macOS can be empty after a restart.
    @MainActor @Observable
    final class RecentFiles {
        static let shared: RecentFiles = .init(EditorSurroundings.app.storage.recentFiles) { NSDocumentController.shared.noteNewRecentDocumentURL($0) }
        static let kept = 20

        private struct Item: Codable {
            let path: String
            let bookmark: Data
        }

        /// Newest first.
        private var items: [Item]
        @ObservationIgnored private let list: URL
        @ObservationIgnored private let bookmarks: FolderAccess.Bookmarks
        /// Tells macOS, for the menu in the Dock.
        @ObservationIgnored private let tellSystem: (URL) -> Void
        private static let log = Logger(subsystem: "com.jsglazer.devdata", category: "recent files")

        init(_ list: URL, bookmarks: FolderAccess.Bookmarks = .init(), tellSystem: @escaping (URL) -> Void = { _ in }) {
            self.list = list
            self.bookmarks = bookmarks
            self.tellSystem = tellSystem
            items = []
            guard FileManager.default.fileExists(atPath: list.path) else { return }
            do { items = try PropertyListDecoder().decode([Item].self, from: Data(contentsOf: list)) } catch {
                Self.log.error("The recent files could not be read: \(error)")
            }
        }

        var urls: [URL] { items.map { URL(filePath: $0.path) } }

        /// Has to be called while the app has access to the file.
        func add(_ url: URL) {
            tellSystem(url)
            do {
                let item = try Item(path: url.path, bookmark: bookmarks.make(url))
                keep(Array(([item] + items.filter { $0.path != item.path }).prefix(Self.kept)))
            } catch { Self.log.error("A recent file could not be remembered: \(error)") }
        }

        /// The file of an entry, also if it was moved or renamed since. Nil if it cannot be found.
        func file(_ url: URL) -> URL? {
            guard let item = items.first(where: { $0.path == url.path }), let file = try? bookmarks.resolve(item.bookmark).url else { return nil }
            // Opening it adds it under its new name.
            if file.path != item.path { keep(items.filter { $0.path != item.path }) }
            return file
        }

        func clear() {
            NSDocumentController.shared.clearRecentDocuments(nil)
            keep([])
        }

        private func keep(_ new: [Item]) {
            items = new
            do {
                try FileManager.default.createDirectory(at: list.deletingLastPathComponent(), withIntermediateDirectories: true)
                try PropertyListEncoder().encode(new).write(to: list, options: .atomic)
            } catch { Self.log.error("The recent files could not be kept: \(error)") }
        }

        /// File names, with the folder where two files have the same name.
        static func titles(_ urls: [URL]) -> [String] {
            let names = Dictionary(grouping: urls, by: \.lastPathComponent)
            return urls.map { url in
                let name = url.lastPathComponent
                return names[name]?.count == 1 ? name : "\(name) — \(url.deletingLastPathComponent().path)"
            }
        }
    }
#endif
