#if os(iOS)
    import UIKit
    import UniformTypeIdentifiers

    /// The questions as alerts, and the system's own panel for a folder.
    @MainActor
    struct AlertPrompts: EditorPrompts {
        func saveBeforeClosing(_ name: String) async -> ClosingAnswer {
            await ask("Save the changes to “\(name)”?", "Without saving, your changes are lost.", [
                ("Save", .default, .save), ("Don’t Save", .destructive, .discard),
            ], otherwise: .cancel)
        }

        func versionToKeep(_ message: String, isMissing: Bool) async -> ConflictAnswer {
            if isMissing { return await ask(message, nil, [("Save It There Again", .default, .mine)], otherwise: .cancel) }
            return await ask(message, "The version you do not keep is saved as a separate copy.", [
                ("Keep My Version", .default, .mine), ("Keep the Other Version", .default, .other),
            ], otherwise: .cancel)
        }

        func folder(for file: URL) async -> URL? {
            let message = "Choose the folder of the file, or one around it. DevData asks only once for each folder."
            let isWanted = await ask(
                "DevData has no access to “\(file.lastPathComponent)” yet.",
                message,
                [("Choose Folder", .default, true)],
                otherwise: false,
            )
            guard isWanted, let presenter = await presenter() else { return nil }
            return await FolderPicker.pick(near: file, from: presenter)
        }

        private func ask<Answer: Sendable>(
            _ title: String, _ message: String?, _ choices: [(title: String, style: UIAlertAction.Style, answer: Answer)], otherwise: Answer,
        ) async -> Answer {
            guard let presenter = await presenter() else { return otherwise }
            return await withCheckedContinuation { continuation in
                let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
                for choice in choices {
                    alert.addAction(UIAlertAction(title: choice.title, style: choice.style) { _ in continuation.resume(returning: choice.answer) })
                }
                alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in continuation.resume(returning: otherwise) })
                presenter.present(alert, animated: true)
                // Without this, an alert that the system refuses to show would leave the file waiting for an answer.
                if alert.presentingViewController == nil { continuation.resume(returning: otherwise) }
            }
        }

        /// What is in front, as soon as nothing is moving. A sheet that is just closing cannot show anything.
        private func presenter() async -> UIViewController? {
            for _ in 0 ..< 100 {
                let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                if var top = scenes.flatMap(\.windows).first(where: \.isKeyWindow)?.rootViewController {
                    while let next = top.presentedViewController { top = next }
                    if !top.isBeingDismissed, !top.isBeingPresented, top.transitionCoordinator == nil { return top }
                }
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return nil }
            }
            return nil
        }
    }

    @MainActor
    private final class FolderPicker: NSObject, UIDocumentPickerDelegate {
        /// The panel does not keep its delegate.
        private static var current: FolderPicker?
        private var continuation: CheckedContinuation<URL?, Never>?

        static func pick(near file: URL, from presenter: UIViewController) async -> URL? {
            await withCheckedContinuation { continuation in
                let delegate = FolderPicker(), panel = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
                delegate.continuation = continuation
                current?.finish(nil)
                current = delegate
                panel.delegate = delegate
                panel.directoryURL = file.deletingLastPathComponent()
                presenter.present(panel, animated: true)
                if panel.presentingViewController == nil { delegate.finish(nil) }
            }
        }

        private func finish(_ url: URL?) {
            continuation?.resume(returning: url)
            continuation = nil
            Self.current = nil
        }

        func documentPicker(_: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { finish(urls.first) }
        func documentPickerWasCancelled(_: UIDocumentPickerViewController) { finish(nil) }
    }

    /// Time to finish writing after the user has left the app.
    @MainActor
    enum BackgroundTime {
        static func during(_ body: () async -> Void) async {
            var id = UIBackgroundTaskIdentifier.invalid
            func end() {
                if id != .invalid { UIApplication.shared.endBackgroundTask(id) }
                id = .invalid
            }
            id = UIApplication.shared.beginBackgroundTask { end() }
            await body()
            end()
        }
    }
#endif
