#if os(macOS)
    import DevDataCore
    import DevDataDrawings
    import DevDataFiles
    import Foundation
    import Observation

    /// One open DevDraw drawing on the Mac: its queries and their stored results. Nothing else of it can be changed here.
    @MainActor @Observable
    final class DrawingEditor: DocumentEditor<DrawingSession>, OpenDocument {
        var data: DrawingData { session.data }

        func undo() { _ = change { try $0.undo() } }
        func redo() { _ = change { try $0.redo() } }
        func refreshed() {}

        /// Where a linked file is, after the user has given access to its folder.
        func location(of file: DrawingData.LinkedFile) async throws -> URL {
            let url = try LinkedSource.location(of: file.path, in: access.url)
            try await surroundings.folders.reach(url, asking: prompts)
            return url
        }

        /// Reads a linked file as it is saved on the disk now.
        func source(of file: DrawingData.LinkedFile) async throws -> LinkedSource {
            let url = try await location(of: file)
            return try await inBackground {
                guard let bytes = try DiskFile(url).contents(memory: SystemMemory.memoryGuard) else { throw CocoaError(.fileReadNoSuchFile) }
                return try LinkedSource(bytes: bytes, path: url.lastPathComponent)
            }
        }

        /// - Parameter source: nil if the linked file cannot be read. Then the old result stays, and the user has seen why.
        func set(_ query: DrawingSession.NewQuery, in alias: String, replacing old: String?, source: LinkedSource?) -> Bool {
            change { try $0.set(query, in: alias, replacing: old, source: source) } != nil
        }

        func removeQuery(_ name: String, in alias: String) { _ = change { try $0.removeQuery(name, in: alias) } }
    }
#endif
