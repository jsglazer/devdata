#if os(macOS)
    import DevDataCore
    import DevDataFiles
    import Foundation

    /// Writes unsaved changes one after another, away from the main thread.
    actor ChangeKeeper<Session: DocumentSession> {
        private let folder: RecoveryFolder
        private let base: [UInt8]
        private var hasBase: Bool
        private var digest: Data?

        init(_ folder: RecoveryFolder, base: [UInt8], hasBase: Bool) {
            self.folder = folder
            self.base = base
            self.hasBase = hasBase
        }

        /// - Parameter session: nil if there is nothing unsaved.
        func update(_ session: Session?) throws {
            guard let session else {
                if hasBase { try folder.remove(); hasBase = false }
                return
            }
            if !hasBase { try folder.begin(base); hasBase = true }
            let known = digest ?? RecoveryFolder.digest(base)
            digest = known
            try folder.keep(session, digest: known)
        }
    }
#endif
