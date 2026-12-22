#if os(macOS)
    import AppKit
    import DevDataCore
    import DevDataFiles
    import os
    import SwiftUI

    /// The open windows, for questions before the app quits and for finding a file that is open already.
    @MainActor
    enum OpenWindows {
        private struct Entry { weak var model: ViewerModel?; weak var window: NSWindow? }
        private static var entries: [Entry] = []

        static func add(_ model: ViewerModel, _ window: NSWindow) {
            entries.removeAll { $0.model == nil || $0.window == nil || $0.model === model }
            entries.append(Entry(model: model, window: window))
        }

        static var models: [ViewerModel] { entries.filter { $0.window != nil }.compactMap(\.model) }
        static func window(of model: ViewerModel) -> NSWindow? { entries.first { $0.model === model }?.window }

        static func model(showing url: URL) -> ViewerModel? {
            models.first { $0.url?.resolvingSymlinksInPath() == url.resolvingSymlinksInPath() && window(of: $0).map(isOpen) == true }
        }

        /// Whether a window was not closed. One in the Dock or in a tab behind another one is open, but macOS calls it invisible.
        static func isOpen(_ window: NSWindow) -> Bool {
            window.isVisible || window.isMiniaturized || (window.tabGroup?.windows.count ?? 0) > 1
        }

        /// The front window with a file, which gets the next tab.
        static func front(besides new: NSWindow) -> NSWindow? {
            let windows = models.compactMap(window(of:))
            return NSApp.orderedWindows.first { $0 !== new && $0.isVisible && windows.contains($0) }
        }
    }

    /// The model of the window in front, which the menu bar works on. A sheet on that window does not change it.
    @MainActor @Observable
    final class FrontWindow {
        static let shared = FrontWindow()
        private(set) weak var model: ViewerModel?

        func enter(_ model: ViewerModel) { self.model = model }
        func leave(_ model: ViewerModel) { if self.model === model { self.model = nil } }
    }

    /// Files that the Finder or another app hands over. Each gets a tab of its own, and an open file is never replaced.
    @MainActor
    final class IncomingFiles {
        static let shared = IncomingFiles()

        var makeWindow: () -> Void = {}
        private var waiting: [@MainActor (ViewerModel) -> Void] = []
        private var isLaunched = false

        func receive(_ urls: [URL]) {
            for url in urls {
                if OpenLink.isLink(url) { receive(link: url) } else { show(url) { $0.open(url) } }
            }
            NSApp.activate()
        }

        /// A link can come from any program, so it only opens a file, and only one that the user has given access to.
        private func receive(link: URL) {
            do {
                let file = try URL(filePath: OpenLink(link).path)
                show(file) { $0.openNamed(file) }
            } catch {
                let message = error.message
                open { $0.fail(message) }
            }
        }

        /// Opens a file that another file names.
        func showNamed(_ file: URL) { show(file) { $0.openNamed(file) } }

        private func show(_ file: URL, _ body: @escaping @MainActor (ViewerModel) -> Void) {
            if let model = OpenWindows.model(showing: file), !model.isUnused {
                OpenWindows.window(of: model)?.makeKeyAndOrderFront(nil)
            } else { open(body) }
        }

        /// Opens something in a window that shows nothing yet, or else in a new tab.
        func open(_ body: @escaping @MainActor (ViewerModel) -> Void) {
            if let model = OpenWindows.models.first(where: { $0.isUnused && OpenWindows.window(of: $0).map(OpenWindows.isOpen) == true }) {
                body(model)
                OpenWindows.window(of: model)?.makeKeyAndOrderFront(nil)
            } else {
                waiting.append(body)
                if isLaunched { makeWindow() }
            }
        }

        /// Files can arrive before the app can make windows, and then SwiftUI makes none by itself.
        func launched() {
            isLaunched = true
            for _ in waiting { makeWindow() }
        }

        /// A new window takes the file it was made for.
        func openWaitingFile(in model: ViewerModel) {
            guard model.isUnused, !waiting.isEmpty else { return }
            waiting.removeFirst()(model)
            model.wantsTab = true
            joinTabs(model)
        }

        /// Puts the window of a new file next to the front one. Called again when the window exists, which can be later.
        func joinTabs(_ model: ViewerModel) {
            guard model.wantsTab, let window = OpenWindows.window(of: model) else { return }
            model.wantsTab = false
            guard let front = OpenWindows.front(besides: window) else { return }
            front.addTabbedWindow(window, ordered: .above)
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// The files opened last. macOS keeps the list, with the permission to open them again, and shows it in the Dock as well.
    @MainActor @Observable
    final class RecentFiles {
        static let shared = RecentFiles()
        /// Newest first. Read once and after each change, not whenever the menu is drawn.
        private(set) var urls = NSDocumentController.shared.recentDocumentURLs

        func add(_ url: URL) {
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
            // The system's list changes a little later.
            urls = Array(([url] + urls.filter { $0.path != url.path }).prefix(NSDocumentController.shared.maximumRecentDocumentCount))
        }

        func clear() {
            NSDocumentController.shared.clearRecentDocuments(nil)
            urls = []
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

    final class AppDelegate: NSObject, NSApplicationDelegate {
        func application(_: NSApplication, open urls: [URL]) { IncomingFiles.shared.receive(urls) }

        func applicationDidFinishLaunching(_: Notification) {
            IncomingFiles.shared.launched()
            let storage = EditorSurroundings.app.storage, now = EditorSurroundings.app.now()
            Task.detached(priority: .background) {
                do { try storage.removeBackups(before: now.addingTimeInterval(-FileSaver.backupLifetime)) } catch {
                    // They only take up space, and the next start tries again.
                    Logger(subsystem: "com.jsglazer.devdata", category: "backups").error("Old backups were not removed: \(error)")
                }
            }
        }

        /// Asks about each file with unsaved changes. Nothing is given up before every question is answered.
        func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
            let models = OpenWindows.models.filter { $0.document?.isSettled == false }
            guard !models.isEmpty else { return .terminateNow }
            Task {
                for model in models {
                    OpenWindows.window(of: model)?.makeKeyAndOrderFront(nil)
                    guard await model.document?.mayClose() ?? true else { app.reply(toApplicationShouldTerminate: false); return }
                }
                for model in models { await model.document?.release() }
                app.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
    }

    /// Connects a window with its model: the close button asks about unsaved changes, and the title bar shows that there are some.
    struct WindowLink: NSViewRepresentable {
        let model: ViewerModel
        let isEdited: Bool

        func makeNSView(context _: Context) -> LinkView { LinkView() }

        func updateNSView(_ view: LinkView, context _: Context) {
            view.model = model
            view.isEdited = isEdited
        }

        final class LinkView: NSView {
            var model: ViewerModel? { didSet { connect() } }
            var isEdited = false { didSet { window?.isDocumentEdited = isEdited } }
            private var guardian: CloseGuard?

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                if let window {
                    // The view stays in its window, so this happens once.
                    let center = NotificationCenter.default
                    center.addObserver(self, selector: #selector(cameToFront), name: NSWindow.didBecomeMainNotification, object: window)
                    center.addObserver(self, selector: #selector(leftFront), name: NSWindow.didResignMainNotification, object: window)
                    center.addObserver(self, selector: #selector(leftFront), name: NSWindow.willCloseNotification, object: window)
                }
                connect()
            }

            @objc private func cameToFront() { if let model { FrontWindow.shared.enter(model) } }
            @objc private func leftFront() { if let model { FrontWindow.shared.leave(model) } }

            private func connect() {
                guard let window, let model, guardian?.model !== model || window.delegate !== guardian else { return }
                OpenWindows.add(model, window)
                IncomingFiles.shared.joinTabs(model)
                if window.isMainWindow { cameToFront() }
                let next = (window.delegate as? CloseGuard)?.next ?? window.delegate
                let guardian = CloseGuard(model: model, next: next)
                self.guardian = guardian
                window.delegate = guardian
            }
        }
    }

    /// Asks before a window closes, and leaves everything else to SwiftUI's own delegate.
    final class CloseGuard: NSObject, NSWindowDelegate {
        let model: ViewerModel
        /// SwiftUI keeps this one alive.
        private(set) weak var next: (any NSWindowDelegate)?

        init(model: ViewerModel, next: (any NSWindowDelegate)?) {
            self.model = model
            self.next = next
        }

        override func responds(to selector: Selector!) -> Bool { super.responds(to: selector) || next?.responds(to: selector) == true }
        override func forwardingTarget(for selector: Selector!) -> Any? { next?.responds(to: selector) == true ? next : super.forwardingTarget(for: selector) }

        func windowShouldClose(_ window: NSWindow) -> Bool {
            guard let editor = model.document,
                  !editor.isSettled || !editor.finishTyping() || !editor.isSettled else { return next?.windowShouldClose?(window) ?? true }
            Task {
                // The question belongs to this file, which can be in a tab behind another one.
                window.makeKeyAndOrderFront(nil)
                guard await editor.mayClose() else { return }
                await editor.release()
                window.close()
            }
            return false
        }
    }

    /// The questions as sheets on the window of the file.
    @MainActor
    struct AlertPrompts: EditorPrompts {
        func saveBeforeClosing(_ name: String) async -> ClosingAnswer {
            let answer = await ask("Save the changes to “\(name)”?", "Without saving, your changes are lost.", ["Save", "Cancel", "Don’t Save"], destructive: 2)
            return [.save, .cancel, .discard][answer]
        }

        func versionToKeep(_ message: String, isMissing: Bool) async -> ConflictAnswer {
            if isMissing { return await ask(message, "", ["Save It There Again", "Cancel"]) == 0 ? .mine : .cancel }
            let details = "The version you do not keep is saved as a separate copy."
            return await [.mine, .other, .cancel][ask(message, details, ["Keep My Version", "Keep the Other Version", "Cancel"])]
        }

        func folder(for file: URL) async -> URL? {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.directoryURL = file.deletingLastPathComponent()
            panel.prompt = "Allow Access"
            panel.message = "DevData has no access to “\(file.lastPathComponent)” yet. Choose its folder, or one around it. "
                + "DevData asks only once for each folder.\n"
                + file.deletingLastPathComponent().path
            return await panel.begin() == .OK ? panel.url : nil
        }

        private func ask(_ title: String, _ details: String, _ buttons: [String], destructive: Int? = nil) async -> Int {
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = details
            for (index, button) in buttons.enumerated() { alert.addButton(withTitle: button).hasDestructiveAction = index == destructive }
            let answer = if let window = NSApp.keyWindow ?? NSApp.mainWindow { await alert.beginSheetModal(for: window) } else { alert.runModal() }
            return max(0, min(buttons.count - 1, answer.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue))
        }
    }
#endif
