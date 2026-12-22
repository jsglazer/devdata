#if os(macOS)
    import DevDataCore
    import DevDataDrawings
    import DevStyleKit
    import SwiftUI

    /// A drawing whose queries can be edited.
    struct DrawingEditorView: View {
        private struct Edited: Identifiable {
            let file: DrawingData.LinkedFile
            let query: DrawingData.Query?
            var id: String { "\(file.alias).\(query?.name ?? "")" }
        }

        let editor: DrawingEditor
        @State private var edited: Edited?
        @State private var removed: Edited?

        var body: some View {
            DrawingDataView(drawing: editor.data, actions: DrawingActions(
                openFile: { file in
                    Task {
                        do { try await IncomingFiles.shared.showNamed(editor.location(of: file)) } catch { editor.message = error.userMessage }
                    }
                },
                edit: { edited = Edited(file: $0, query: $1) },
                remove: { removed = Edited(file: $0, query: $1) },
            ))
            .sheet(item: $edited) { DrawingQueryView(editor: editor, file: $0.file, old: $0.query).devStyle(AppStyle.store, requested: nil) }
            .alert("Remove “\(removed?.id ?? "")”?", isPresented: Binding { removed != nil } set: { if !$0 { removed = nil } },
                   presenting: removed)
            { removed in
                Button("Remove", role: .destructive) { if let query = removed.query { editor.removeQuery(query.name, in: removed.file.alias) } }
                Button("Cancel", role: .cancel) {}
            } message: { removed in
                let users = removed.query.map { editor.session.labels(using: $0.name, in: removed.file.alias) } ?? []
                Text(users.isEmpty ? "No label uses it." : "Labels use it and would show that it is missing: \(users.joined(separator: ", "))")
            }
        }
    }

    /// Writes one query, and shows what it finds in the data file.
    private struct DrawingQueryView: View {
        private static let example = "column WHERE State = \"MS\" AND year >= 2020 UNIQUE SORT year DESC"

        @Environment(\.dsTheme) private var theme
        @Environment(\.dismiss) private var dismiss
        let editor: DrawingEditor
        let file: DrawingData.LinkedFile
        let old: DrawingData.Query?
        @State private var query: DrawingSession.NewQuery
        @State private var source: LinkedSource?
        /// Why the data file cannot be read. Nil while it is being read.
        @State private var unreadable: String?

        init(editor: DrawingEditor, file: DrawingData.LinkedFile, old: DrawingData.Query?) {
            self.editor = editor
            self.file = file
            self.old = old
            _query = State(initialValue: .init(name: old?.name ?? "", table: old?.table ?? "", text: old?.text ?? ""))
        }

        var body: some View {
            let isEmpty = query.name.isEmpty || query.text.isEmpty
            let problem = editor.session.problem(with: query, in: file.alias, replacing: old?.name, source: source)
            VStack(alignment: .leading, spacing: 12) {
                Text(old == nil ? "New Query for \(file.alias)" : "Edit \(file.alias).\(old?.name ?? "")").font(theme.uiFont.bold())
                Form {
                    TextField("Name", text: $query.name)
                    if let source, source.tables.count > 1 || source.tables.first?.isEmpty == false {
                        Picker("Table", selection: $query.table) {
                            ForEach(source.tables, id: \.self) { Text($0.isEmpty ? "The whole file" : $0).tag($0) }
                            if !source.tables
                                .contains(query.table) { Text(query.table.isEmpty ? "Choose a table" : "\(query.table) (missing)").tag(query.table) }
                        }
                    }
                }
                SQLTextView(text: $query.text, theme: theme).frame(height: 66)
                Text("For example: \(Self.example)").foregroundStyle(theme.color("muted"))
                if let source {
                    Text("Columns: \(source.columns(of: query.table).joined(separator: ", "))").foregroundStyle(theme.color("muted")).lineLimit(4)
                        .textSelection(.enabled)
                } else if let unreadable {
                    Text("\(unreadable) \(old == nil ? "The query gets a result when DevDraw reloads its data." : "The old result stays.")")
                        .foregroundStyle(theme.color("error"))
                } else { ProgressView().controlSize(.small) }
                result.frame(maxWidth: .infinity, alignment: .leading)
                if let problem, !isEmpty { Text(problem).foregroundStyle(theme.color("error")).textSelection(.enabled) }
                Spacer(minLength: 0)
                HStack {
                    Text("The drawing is written only when you save it.").foregroundStyle(theme.color("muted"))
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Done") { if editor.set(query, in: file.alias, replacing: old?.name, source: source) { dismiss() } }
                        .keyboardShortcut(.defaultAction).disabled(isEmpty || problem != nil || (source == nil && unreadable == nil))
                }
            }
            .font(theme.uiFont)
            .padding()
            .frame(width: 600)
            .frame(minHeight: 380)
            .task {
                do {
                    let read = try await editor.source(of: file)
                    source = read
                    if old == nil, !read.tables.contains(query.table), let first = read.tables.first { query.table = first }
                } catch { unreadable = error.userMessage }
            }
        }

        @ViewBuilder private var result: some View {
            if let source, !query.text.isEmpty {
                switch Result(catching: { () throws(DrawingProblem) in try source.result(of: query.text, table: query.table) }) {
                case let .success(text): Text(text.map { "= \($0)" } ?? "No match").lineLimit(4).textSelection(.enabled)
                case .failure: EmptyView()
                }
            }
        }
    }

    /// Every difference between the last save and now, as old and new texts.
    struct DrawingReview: View {
        @Environment(\.dsTheme) private var theme
        @Environment(\.dismiss) private var dismiss
        let editor: DrawingEditor

        var body: some View {
            let changes = editor.session.savedData.changes(to: editor.data)
            VStack(alignment: .leading, spacing: 12) {
                Text(changes.count == 1 ? "1 Unsaved Change" : "\(changes.count) Unsaved Changes").font(theme.uiFont.bold())
                Table(changes) {
                    TableColumn("Query") { Text($0.key) }
                    TableColumn("Part") { Text($0.part) }
                    TableColumn("Old") { change in Text(change.old ?? "").help(change.old ?? "") }
                    TableColumn("New") { change in Text(change.new ?? "").help(change.new ?? "") }
                }
                HStack {
                    Spacer()
                    Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Save") { dismiss(); Task { await editor.save() } }.keyboardShortcut(.defaultAction).disabled(!editor.isDirty)
                }
            }
            .font(theme.uiFont)
            .padding()
            .frame(minWidth: 700, minHeight: 340)
        }
    }
#endif
