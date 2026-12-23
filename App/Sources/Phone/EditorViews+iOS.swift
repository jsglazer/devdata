#if os(iOS)
    import DevDataCore
    import DevDataFiles
    import DevDataSQL
    import DevStyleKit
    import SwiftUI

    /// The open file: its table, its tree or its SQL, one at a time.
    struct EditorView: View {
        private enum Page: String { case table = "Table", tree = "Tree", sql = "SQL" }

        @Environment(\.dsTheme) private var theme
        @Bindable var editor: FileEditor
        let jump: GridJump?
        @State private var sheet = ValueSheet()

        var body: some View {
            VStack(spacing: 0) {
                // A file without a table has only a tree.
                if editor.session.current.original.hasTable {
                    Picker("View", selection: Binding { page } set: { show($0) }) {
                        ForEach(pages, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("view")
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(theme.color("panel"))
                    if page != .sql { FilterBar(editor: editor) }
                }
                switch page {
                case .table:
                    GridView(rows: GridRows(editor), theme: theme, jumps: [jump, editor.jump]) { open(ValueTyping(editor, line: $0, column: $1)) }
                case .tree:
                    TreeView(editor: editor, revision: editor.revision, theme: theme, jump: editor.treeJump) { open(ValueTyping(editor, node: $0, name: $1)) }
                case .sql: SQLPane(model: editor.sql) { open($0) }
                }
            }
            .sheet(item: $sheet.open) { typing in
                ValueView(sheet: sheet, typing: typing) { editor.sql.isShown = false; editor.show(tree: true, at: $0) }.devStyle(AppStyle.store, requested: nil)
            }
            .onChange(of: editor.id, initial: true) {
                sheet.open = nil
                editor.finishTyping = { [weak sheet] in sheet?.finish() ?? true }
            }
        }

        private var pages: [Page] { editor.session.current.original.hasTree ? [.table, .tree, .sql] : [.table, .sql] }
        private var page: Page { editor.sql.isShown ? .sql : editor.showsTree ? .tree : .table }

        private func show(_ page: Page) {
            editor.sql.isShown = page == .sql
            if page != .sql { editor.show(tree: page == .tree) }
        }

        private func open(_ typing: ValueTyping) { if !editor.isSaving { sheet.open = typing } }
    }

    private struct FilterBar: View {
        @Environment(\.dsTheme) private var theme
        let editor: FileEditor

        var body: some View {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    ExactField(text: choice(\.pattern, delay: .milliseconds(250)), prompt: "Filter (regular expression)", theme: theme)
                    if editor.isFiltering { ProgressView() }
                    Menu("Filter Options", systemImage: isNarrowed ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") {
                        Toggle("Match Case", isOn: Binding { !editor.filter.ignoresCase } set: { choice(\.ignoresCase).wrappedValue = !$0 })
                        Picker("Column", selection: choice(\.column)) {
                            Text("All Columns").tag(Int?.none)
                            ForEach(Array(editor.session.current.original.columns.enumerated()), id: \.offset) { Text($1).tag(Int?.some($0)) }
                        }
                    }
                    .labelStyle(.iconOnly)
                    .imageScale(.large)
                }
                if let problem = editor.filterProblem { Text(problem).foregroundStyle(theme.color("error")) }
            }
            .font(theme.uiFont)
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
            .background(theme.color("panel"))
        }

        private var isNarrowed: Bool { editor.filter.column != nil || !editor.filter.ignoresCase }

        private func choice<Value>(_ path: WritableKeyPath<FileEditor.FilterChoice, Value>, delay: Duration = .zero) -> Binding<Value> {
            Binding { editor.filter[keyPath: path] } set: { value in
                var new = editor.filter
                new[keyPath: path] = value
                editor.setFilter(new, delay: delay)
            }
        }
    }

    /// The statement, and below it the rows it found. Only SELECT: the module with UPDATE and DELETE is not in this app.
    struct SQLPane: View {
        @Environment(\.dsTheme) private var theme
        @Environment(\.scenePhase) private var phase
        @Bindable var model: SQLModel
        let open: (ValueTyping) -> Void
        @State private var showsHelp = false

        var body: some View {
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    if model.isRunning {
                        Button("Stop") { model.cancel() }.buttonStyle(.bordered)
                        ProgressView()
                    } else {
                        Button("Run") { hideKeyboard(); model.run() }.buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
                    }
                    SavedQueriesMenu(model: model)
                    Spacer()
                    Menu("SQL Options", systemImage: "ellipsis.circle") {
                        Toggle("NA is missing", isOn: Binding { !model.naIsText } set: { model.setNAIsText(!$0) })
                        Button("SQL Help", systemImage: "questionmark.circle") { showsHelp = true }
                    }
                    .labelStyle(.iconOnly)
                    .imageScale(.large)
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                SavedQueriesNotice(queries: model.queries)
                ExactTextView(text: $model.text, theme: theme, label: "SQL statement").frame(height: 96)
                Divider()
                if let message = model.problem ?? (model.status.isEmpty ? nil : model.status) {
                    Text(message)
                        .foregroundStyle(theme.color(model.problem == nil ? "muted" : "error"))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .accessibilityIdentifier("sql status")
                }
                if let result = model.result {
                    GridView(rows: GridRows(result, number: model.resultNumber), theme: theme) { row, column in
                        open(ValueTyping(result: "\(result.columns[column]) · Row \(row + 1)", result.text(row: row, column: column)))
                    }
                } else {
                    Text("SELECT finds rows of this file, also those that the filter hides. UPDATE and DELETE are in the Mac app only.")
                        .foregroundStyle(theme.color("muted")).padding().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .font(theme.uiFont)
            .background(theme.color("panel"))
            .task { await model.queries.load() }
            .onChange(of: phase) { if phase == .active { Task { await model.queries.load() } } }
            .sheet(isPresented: $showsHelp) {
                NavigationStack {
                    SQLHelp(names: model.names)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showsHelp = false } } }
                }
                .devStyle(AppStyle.store, requested: nil)
            }
        }

        private func hideKeyboard() { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
    }

    /// Every difference between the last save and now, as old and new values.
    struct ReviewView: View {
        @Environment(\.dsTheme) private var theme
        @Environment(\.dismiss) private var dismiss
        let editor: FileEditor
        @State private var changes: ChangeList?

        var body: some View {
            NavigationStack {
                Group {
                    if let changes {
                        List(0 ..< changes.count, id: \.self) { index in
                            let change = changes[index]
                            VStack(alignment: .leading, spacing: 3) {
                                Text([change.row.map { "Row \($0)" }, change.column].compactMap(\.self).joined(separator: " · "))
                                    .foregroundStyle(theme.color("muted"))
                                Text(change.old ?? "no value").strikethrough().foregroundStyle(theme.color("muted"))
                                Text(change.new ?? "no value")
                                if let note = change.note { Text(note).foregroundStyle(theme.color("error")) }
                            }
                            .textSelection(.enabled)
                            .listRowBackground(theme.color("panel"))
                        }
                    } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
                }
                .scrollContentBackground(.hidden)
                .background(theme.color("bg"))
                .font(theme.uiFont)
                .navigationTitle(changes.map { "\(SQLModel.count($0.count, "Unsaved Change"))" } ?? "Unsaved Changes")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { dismiss(); Task { await BackgroundTime.during { await editor.save() } } }.disabled(!editor.isDirty)
                    }
                }
            }
            .task {
                let saved = editor.session.saved, current = editor.session.current
                changes = await Task.detached { ChangeList(from: saved, to: current) }.value
            }
        }
    }

    /// The versions of a file before each save on this device. One of them can take the place of the file.
    struct RestoreView: View {
        @Environment(\.dsTheme) private var theme
        @Environment(\.dismiss) private var dismiss
        let document: any OpenDocument
        @State private var versions: [BackupFolder.Version] = []
        @State private var problem: String?
        @State private var chosen: BackupFolder.Version?

        var body: some View {
            NavigationStack {
                List {
                    if let problem { Text(problem).foregroundStyle(theme.color("error")) }
                    if versions.isEmpty { Text("There are no previous versions. DevData keeps one for 30 days each time you save.") }
                    if document.isDirty { Text("Save or undo your changes first.").foregroundStyle(theme.color("error")) }
                    ForEach(versions) { version in
                        Button { chosen = version } label: {
                            HStack {
                                Text("Replaced \(version.date.formatted(date: .abbreviated, time: .standard))")
                                Spacer()
                                Text(version.size.formatted(.byteCount(style: .file))).foregroundStyle(theme.color("muted"))
                            }
                        }
                        .disabled(document.isDirty)
                    }
                }
                .font(theme.uiFont)
                .navigationTitle("Previous Versions")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
                .alert("Restore this version?", isPresented: Binding { chosen != nil } set: { if !$0 { chosen = nil } }, presenting: chosen) { version in
                    Button("Restore") { dismiss(); Task { await BackgroundTime.during { _ = await document.restore(version) } } }
                    Button("Cancel", role: .cancel) {}
                } message: { _ in Text("The version that is replaced is kept as well.") }
            }
            .onAppear { do { versions = try document.backups.versions() } catch { problem = error.localizedDescription } }
        }
    }

    /// On the start screen: files whose changes were not saved the last time, for example because the system has ended the app in the background.
    struct UnsavedFilesView: View {
        @Environment(\.dsTheme) private var theme
        let model: ViewerModel
        @State private var files: [URL] = []

        var body: some View {
            VStack(spacing: 10) {
                if !files.isEmpty {
                    Text("Changes to these files were not saved:")
                    ForEach(files, id: \.self) { file in Button(file.lastPathComponent) { open(file) }.buttonStyle(.bordered) }
                }
            }
            .padding()
            // If the folder cannot be read, opening a file says so.
            .onAppear { files = (try? model.surroundings.storage.filesWithUnsavedChanges()) ?? [] }
        }

        private func open(_ file: URL) {
            if let found = RecentFiles.shared.file(file) { model.open(found) } else {
                model.fail("“\(file.lastPathComponent)” could not be opened from here. Open it with the folder button to get your changes back.")
            }
        }
    }
#endif
