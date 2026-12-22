#if os(macOS)
    import Foundation

    /// Permission to use a file the user chose, for as long as this exists.
    final class FileAccess: Sendable {
        let url: URL
        private let isScoped: Bool

        init(_ url: URL) {
            self.url = url
            isScoped = url.startAccessingSecurityScopedResource()
        }

        deinit { if isScoped { url.stopAccessingSecurityScopedResource() } }
    }
#endif
