import DevDataCore
import Foundation

/// The folders that the user has given access to, for files that another app or a drawing only names. They are asked for once and kept.
@MainActor
final class FolderAccess {
    /// Turns a folder that the user picked into something that can be kept, and back. Tests replace this.
    struct Bookmarks: Sendable {
        #if os(macOS)
            private static let making: URL.BookmarkCreationOptions = .withSecurityScope, resolving: URL.BookmarkResolutionOptions = [
                .withSecurityScope,
                .withoutUI,
            ]
        #else
            /// On iPhone and iPad a bookmark always keeps the permission.
            private static let making: URL.BookmarkCreationOptions = [], resolving: URL.BookmarkResolutionOptions = [.withoutUI]
        #endif

        var make: @Sendable (URL) throws -> Data = { try $0.bookmarkData(options: making) }
        var resolve: @Sendable (Data) throws -> (url: URL, isStale: Bool) = { data in
            var isStale = false
            let url = try URL(resolvingBookmarkData: data, options: resolving, bookmarkDataIsStale: &isStale)
            return (url, isStale)
        }
    }

    enum Problem: UserProblem {
        case otherFolder(file: String), notGiven(file: String)

        var message: String {
            switch self {
            case let .otherFolder(file): "“\(file)” is not in the folder you chose, so DevData still has no access to it."
            case let .notGiven(file): "DevData has no access to “\(file)”. Open it again and choose its folder, or open the file itself."
            }
        }
    }

    private struct Item: Codable {
        let path: String
        let bookmark: Data
    }

    private let list: URL
    private let bookmarks: Bookmarks
    private let canRead: (URL) -> Bool
    /// Open until the app quits.
    private var opened: [String: FileAccess] = [:]

    init(_ list: URL, bookmarks: Bookmarks = Bookmarks(), canRead: @escaping (URL) -> Bool = { FileManager.default.isReadableFile(atPath: $0.path) }) {
        self.list = list
        self.bookmarks = bookmarks
        self.canRead = canRead
    }

    /// Whether a file can be read, or could be if it were there. Opens a folder that the user has given access to earlier.
    func reaches(_ file: URL) throws -> Bool {
        func isOpen() -> Bool { canRead(file) || canRead(file.deletingLastPathComponent()) }
        if isOpen() { return true }
        for item in try items() where opened[item.path] == nil && Self.contains(item.path, file) {
            // One that was moved or deleted is asked for again.
            guard let (url, isStale) = try? bookmarks.resolve(item.bookmark) else { continue }
            opened[item.path] = FileAccess(url)
            if isStale { try keep(url) }
            if isOpen() { return true }
        }
        return false
    }

    /// Asks for the folder only if it is needed.
    func reach(_ file: URL, asking prompts: any EditorPrompts) async throws {
        if try reaches(file) { return }
        guard let folder = await prompts.folder(for: file) else { throw Problem.notGiven(file: file.lastPathComponent) }
        guard Self.contains(folder.path, file) else { throw Problem.otherFolder(file: file.lastPathComponent) }
        opened[folder.path] = FileAccess(folder)
        try keep(folder)
    }

    private static func contains(_ folder: String, _ file: URL) -> Bool {
        let folder = URL(filePath: folder).resolvingSymlinksInPath().pathComponents, file = file.resolvingSymlinksInPath().pathComponents
        return file.count > folder.count && file.starts(with: folder)
    }

    private func items() throws -> [Item] {
        guard FileManager.default.fileExists(atPath: list.path) else { return [] }
        let data = try Data(contentsOf: list)
        do { return try PropertyListDecoder().decode([Item].self, from: data) } catch {
            // A damaged list is set aside, so that the folders are asked for again.
            let name = list.deletingPathExtension().lastPathComponent
            let aside = list.deletingLastPathComponent().appending(path: "\(name) (damaged \(UUID().uuidString)).\(list.pathExtension)")
            try FileManager.default.moveItem(at: list, to: aside)
            return []
        }
    }

    private func keep(_ folder: URL) throws {
        let item = try Item(path: folder.path, bookmark: bookmarks.make(folder))
        try FileManager.default.createDirectory(at: list.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListEncoder().encode(items().filter { $0.path != item.path } + [item]).write(to: list, options: .atomic)
    }
}
