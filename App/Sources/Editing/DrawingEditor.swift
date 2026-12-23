import DevDataCore
import DevDataDrawings
import DevDataFiles
import Foundation
import Observation

/// One open DevDraw drawing: its queries and their stored results. Only the Mac app can change them, see `RowChanges.swift`.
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
}
