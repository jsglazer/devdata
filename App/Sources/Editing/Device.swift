import DevDataCore
import os
import SwiftUI

/// What texts call the device, and where they say that something is.
@MainActor
enum Device {
    #if os(macOS)
        static let name = "this Mac"
        static func place(of copy: URL, besides _: URL) -> String { copy.path }
    #else
        private static let model = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        static let name = "this \(model)"

        /// Paths mean nothing on an iPhone, so this says how to find the copy.
        static func place(of copy: URL, besides file: URL) -> String {
            let isBeside = copy.deletingLastPathComponent().resolvingSymlinksInPath() == file.deletingLastPathComponent().resolvingSymlinksInPath()
            return "“\(copy.lastPathComponent)”, " +
                (isBeside ? "in the folder of the file." : "in the Files app under On My \(model) > DevData > Conflict Copies.")
        }
    #endif
}

extension View {
    /// A fixed size for a sheet on the Mac. On iPhone and iPad a sheet has the size that the system gives it.
    func sheetSize(width: CGFloat, height: CGFloat? = nil) -> some View {
        #if os(macOS)
            frame(width: width, height: height)
        #else
            self
        #endif
    }

    func sheetSize(minWidth: CGFloat, minHeight: CGFloat) -> some View {
        #if os(macOS)
            frame(minWidth: minWidth, minHeight: minHeight)
        #else
            self
        #endif
    }
}

extension EditorSurroundings {
    /// Also those of files that were not saved again since.
    func removeOldBackups() {
        let storage = storage, limit = now().addingTimeInterval(-FileSaver.backupLifetime)
        Task.detached(priority: .background) {
            do { try storage.removeBackups(before: limit) } catch {
                // They only take up space, and the next start tries again.
                Logger(subsystem: "com.jsglazer.devdata", category: "backups").error("Old backups were not removed: \(error)")
            }
        }
    }
}
