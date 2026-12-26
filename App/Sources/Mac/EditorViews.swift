#if os(macOS)
    import DevDataCore
    import DevDataFiles
    import DevStyleKit
    import SwiftUI

    /// The filter above the table, and the table or the tree.
    struct EditorView: View {
        @Environment(\.dsTheme) private var theme
        @Bindable var editor: FileEditor
        let jump: GridJump?
        let focusesFilter: Int
        @FocusState private var isFilterFocused: Bool

        var body: some View {
            VStack(spacing: 0) {
                // The filter works on the rows of the table, so a file without one has no filter.
                if editor.session.current.original.hasTable { filterBar }
                VSplitView {
                    Group {
                        if editor.showsTree {
                            TreeView(editor: editor, revision: editor.revision, theme: theme, jump: editor.treeJump)
                        } else {
                            GridView(editor: editor, revision: editor.revision, theme: theme, jump: jump)
                        }
                    }
                    .frame(minHeight: 80, maxHeight: .infinity)
                    if editor.sql.isShown { SQLPane(model: editor.sql).frame(minHeight: 150, idealHeight: 280, maxHeight: .infinity) }
                }
            }
            .onChange(of: focusesFilter) { isFilterFocused = true }
        }

        private var filterBar: some View {
            HStack(spacing: 8) {
                if editor.session.current.original.hasTree {
                    Picker("View", selection: Binding { editor.showsTree } set: { editor.show(tree: $0) }) {
                        Text("Table").tag(false)
                        Text("Tree").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityIdentifier("view")
                }
                TextField("Filter with a regular expression", text: choice(\.pattern, delay: .milliseconds(250)))
                    .textFieldStyle(.roundedBorder)
                    .font(theme.monoFont)
                    .autocorrectionDisabled()
                    .focused($isFilterFocused)
                    .onExitCommand { editor.setFilter(.init(column: editor.filter.column, ignoresCase: editor.filter.ignoresCase)) }
                    .accessibilityIdentifier("filter")
                Picker("Column", selection: choice(\.column)) {
                    Text("All Columns").tag(Int?.none)
                    ForEach(Array(editor.session.current.columns.enumerated()), id: \.offset) { Text($1).tag(Int?.some($0)) }
                }
                .labelsHidden()
                .fixedSize()
                Toggle("Match Case", isOn: Binding { !editor.filter.ignoresCase } set: { choice(\.ignoresCase).wrappedValue = !$0 })
                if editor.isFiltering { ProgressView().controlSize(.small) }
                if let problem = editor.filterProblem { Text(problem).foregroundStyle(theme.color("error")).lineLimit(1) }
            }
            .font(theme.uiFont)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(theme.color("panel"))
        }

        private func choice<Value>(_ path: WritableKeyPath<FileEditor.FilterChoice, Value>, delay: Duration = .zero) -> Binding<Value> {
            Binding { editor.filter[keyPath: path] } set: { value in
                var new = editor.filter
                new[keyPath: path] = value
                editor.setFilter(new, delay: delay)
            }
        }
    }

    /// Every difference between the last save and now, as old and new values.
    struct ReviewView: View {
        @Environment(\.dsTheme) private var theme
        @Environment(\.dismiss) private var dismiss
        let editor: FileEditor
        @State private var changes: ChangeList?

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                Text(title).font(theme.uiFont.bold())
                if let changes { ChangeTable(changes: changes, theme: theme) } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
                HStack {
                    Text("Row numbers are those of the file as it was opened.").foregroundStyle(theme.color("muted"))
                    Spacer()
                    Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Save") { dismiss(); Task { await editor.save() } }.keyboardShortcut(.defaultAction).disabled(!editor.session.isDirty)
                }
            }
            .font(theme.uiFont)
            .padding()
            .frame(minWidth: 640, minHeight: 400)
            .task {
                let saved = editor.session.saved, current = editor.session.current
                changes = await Task.detached { ChangeList(from: saved, to: current) }.value
            }
        }

        private var title: String {
            guard let changes else { return "Unsaved Changes" }
            return changes.count == 1 ? "1 Unsaved Change" : "\(changes.count.formatted()) Unsaved Changes"
        }
    }

    /// A native table, because there can be as many changes as rows.
    struct ChangeTable: NSViewRepresentable {
        let changes: ChangeList
        let theme: DSTheme

        func makeCoordinator() -> Source { Source(changes: changes, theme: theme) }

        func makeNSView(context: Context) -> NSScrollView {
            let table = NSTableView()
            for (title, width) in zip(Source.titles, [70, 130, 210, 210, 180] as [CGFloat]) {
                let column = NSTableColumn(identifier: .init(title))
                column.title = title
                column.width = width
                table.addTableColumn(column)
            }
            table.backgroundColor = theme.platformColor("bg")
            table.styleHeader(theme)
            table.rowHeight = GridMetrics.rowHeight(fontSize: theme.size("ui-size"))
            table.style = .plain
            table.dataSource = context.coordinator
            table.delegate = context.coordinator
            table.setAccessibilityLabel("Changes")
            let view = NSScrollView()
            view.documentView = table
            view.hasVerticalScroller = true
            view.hasHorizontalScroller = true
            return view
        }

        func updateNSView(_: NSScrollView, context _: Context) {}

        @MainActor
        final class Source: NSObject, NSTableViewDataSource, NSTableViewDelegate {
            static let titles = ["Row", "Column", "Old Value", "New Value", "Note"]
            private let changes: ChangeList
            private let theme: DSTheme

            init(changes: ChangeList, theme: DSTheme) {
                self.changes = changes
                self.theme = theme
            }

            func numberOfRows(in _: NSTableView) -> Int { changes.count }

            func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
                guard let title = column?.identifier.rawValue else { return nil }
                let id = NSUserInterfaceItemIdentifier("change")
                let label = table.makeView(withIdentifier: id, owner: nil) as? NSTextField ?? NSTextField(labelWithString: "")
                label.identifier = id
                label.lineBreakMode = .byTruncatingTail
                label.font = theme.platformFont("ui-font", sizeToken: "ui-size")
                label.textColor = theme.platformColor("fg")
                let text = Self.text(changes[row], title)
                label.stringValue = text
                // The whole value, for texts that are too long for the column.
                label.toolTip = text
                return label
            }

            static func text(_ item: ChangeList.Item, _ title: String) -> String {
                switch title {
                case "Row": item.isOutsideRows || [.columnAdded, .columnDeleted, .columnMoved].contains(item.kind) ? "" : [
                        item.table,
                        item.row.map(String.init) ?? "new",
                    ].compactMap(\.self).joined(separator: " ")
                case "Note":
                    switch item.kind {
                    case .columnAdded: "Column inserted"
                    case .columnDeleted: "Column deleted"
                    case .columnMoved: "Column moved"
                    case .added, .deleted, .changed: item.note ?? ""
                    }
                case "Column":
                    switch item.kind {
                    case .added: "Row added"
                    case .deleted: "Row deleted"
                    case .changed, .columnAdded, .columnDeleted, .columnMoved: item.column ?? ""
                    }
                case "Old Value": item.old ?? ""
                default: item.new ?? ""
                }
            }
        }
    }

    /// The kept versions of a file. One of them can take the place of the file.
    struct RestoreView: View {
        @Environment(\.dsTheme) private var theme
        @Environment(\.dismiss) private var dismiss
        let document: any OpenDocument
        @State private var versions: [BackupFolder.Version] = []
        @State private var problem: String?
        @State private var selection: URL?

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                Text("Restore a Previous Version").font(theme.uiFont.bold())
                if let problem { Text(problem).foregroundStyle(theme.color("error")) }
                if versions.isEmpty {
                    Text("There are no previous versions. DevData keeps one for 30 days each time you save.")
                        .foregroundStyle(theme.color("muted")).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(versions, selection: $selection) { version in
                        HStack {
                            Text("Replaced \(version.date.formatted(date: .abbreviated, time: .standard))")
                            Spacer()
                            Text(version.size.formatted(.byteCount(style: .file))).foregroundStyle(theme.color("muted"))
                        }
                    }
                }
                HStack {
                    Text(document.isDirty ? "Save or undo your changes first." : "The version that is replaced is kept as well.")
                        .foregroundStyle(theme.color("muted"))
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Restore", action: restore).keyboardShortcut(.defaultAction).disabled(selection == nil || document.isDirty)
                }
            }
            .font(theme.uiFont)
            .padding()
            .frame(minWidth: 520, minHeight: 320)
            .onAppear { do { versions = try document.backups.versions() } catch { problem = error.localizedDescription } }
        }

        private func restore() {
            guard let version = versions.first(where: { $0.id == selection }) else { return }
            dismiss()
            Task { await document.restore(version) }
        }
    }

    /// On the start screen: files whose changes were not saved the last time.
    struct UnsavedFilesView: View {
        @Environment(\.dsTheme) private var theme
        let storage: AppFolders
        @State private var files: [URL] = []

        var body: some View {
            VStack(spacing: 6) {
                if !files.isEmpty {
                    Text("Changes to these files were not saved. Open a file to get them back.")
                    ForEach(files, id: \.self) { Text($0.path).foregroundStyle(theme.color("muted")).textSelection(.enabled) }
                }
            }
            .padding()
            .onAppear {
                // A file that is open in another window is being edited there. If the folder cannot be read, opening a file says so.
                files = ((try? storage.filesWithUnsavedChanges()) ?? []).filter { OpenWindows.model(showing: $0) == nil }
            }
        }
    }

    /// The commands for the file in the front window.
    struct EditorCommands: Commands {
        var body: some Commands {
            CommandGroup(after: .newItem) { RecentItems() }
            CommandGroup(replacing: .saveItem) { FileItems() }
            CommandGroup(replacing: .undoRedo) { UndoItems() }
            CommandGroup(after: .pasteboard) { TableItems() }
        }
    }

    private struct RecentItems: View {
        var body: some View {
            let urls = RecentFiles.shared.urls
            Menu("Open Recent") {
                ForEach(Array(zip(urls, RecentFiles.titles(urls))), id: \.0) { url, title in
                    // Like a file from the Finder: in a window of its own, never over an open file.
                    Button(title) { open(url) }
                }
                Divider()
                Button("Clear Menu") { RecentFiles.shared.clear() }.disabled(urls.isEmpty)
            }
        }

        private func open(_ url: URL) {
            if let file = RecentFiles.shared.file(url) { IncomingFiles.shared.receive([file]); return }
            IncomingFiles.shared.open { $0.fail("“\(url.lastPathComponent)” could not be found. It was in \(url.deletingLastPathComponent().path).") }
        }
    }

    /// SwiftUI brings a menu up to date only when it is opened, and macOS ignores the shortcut of an item that is still grey from before.
    /// So items with a shortcut are never disabled. They look at the front window when they are used, and beep if they have nothing to do.
    private struct FileItems: View {
        var body: some View {
            // Replacing this group also removes the Close item of SwiftUI. Each tab is a window, so this closes one tab.
            Button("Close") { (NSApp.keyWindow ?? NSApp.mainWindow)?.performClose(nil) }.keyboardShortcut("w")
            Divider()
            ShortcutItem("Save") { model in model.document.map { document in Task { await document.save() } } != nil }.keyboardShortcut("s")
            ShortcutItem("Refresh") { $0.refresh() }.keyboardShortcut("r")
            ShortcutItem("Review Changes…") { model in
                guard model.document?.isDirty == true else { return false }
                model.show(.review)
                return true
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            Button("Restore Previous Version…") { FrontWindow.shared.model?.show(.restore) }.disabled(FrontWindow.shared.model?.document == nil)
        }
    }

    private struct ShortcutItem: View {
        let title: String
        /// Returns false if there is nothing to do.
        let action: @MainActor (ViewerModel) -> Bool

        init(_ title: String, action: @escaping @MainActor (ViewerModel) -> Bool) {
            self.title = title
            self.action = action
        }

        var body: some View {
            Button(title) { if FrontWindow.shared.model.map(action) != true { NSSound.beep() } }
        }
    }

    private struct UndoItems: View {
        var body: some View {
            Button("Undo") { perform(Selector(("undo:"))) { $0.undo() } }.keyboardShortcut("z")
            Button("Redo") { perform(Selector(("redo:"))) { $0.redo() } }.keyboardShortcut("z", modifiers: [.command, .shift])
        }

        /// While text is typed, undo belongs to that text.
        private func perform(_ action: Selector, _ change: (any OpenDocument) -> Void) {
            if NSApp.keyWindow?.firstResponder is NSText {
                NSApp.sendAction(action, to: nil, from: nil)
            } else if let document = FrontWindow.shared.model?.document { change(document) }
        }
    }

    private struct TableItems: View {
        var body: some View {
            Divider()
            ShortcutItem("Fill Down") { $0.editor?.fillCells(true) == true }.keyboardShortcut("d")
            // Command-R is Refresh.
            ShortcutItem("Fill Right") { $0.editor?.fillCells(false) == true }.keyboardShortcut("r", modifiers: [.command, .option])
            Divider()
            ShortcutItem("Add Row") { model in
                guard let editor = model.editor, editor.session.current.canAddRows else { return false }
                let row = editor.selectedRows().last
                guard row?.isInGrid != false else { return false }
                editor.addRow(after: row)
                return true
            }
            .keyboardShortcut("n", modifiers: [.command, .option])
            ShortcutItem(FrontWindow.shared.model?.editor?.sql.isShown == true ? "Hide SQL" : "Show SQL") { model in
                guard let editor = model.editor, editor.session.current.original.hasTable, editor.finishTyping() else { return false }
                editor.sql.isShown.toggle()
                return true
            }
            .keyboardShortcut("s", modifiers: [.command, .option])
            ShortcutItem(FrontWindow.shared.model?.editor?.showsTree == true ? "Show Table" : "Show Tree") { model in
                guard let editor = model.editor, editor.session.current.original.hasTree, editor.session.current.original.hasTable else { return false }
                editor.show(tree: !editor.showsTree)
                return true
            }
            .keyboardShortcut("j", modifiers: [.command, .option])
            ShortcutItem("Filter…") { model in
                guard model.editor?.session.current.original.hasTable == true else { return false }
                model.focusFilter()
                return true
            }
            .keyboardShortcut("f")
        }
    }
#endif
