#if os(macOS)
    import DevDataCore
    import DevStyleKit
    import SwiftUI

    /// The saved queries of the file. Choosing one runs it.
    struct SavedQueriesMenu: View {
        private enum Sheet: String, Identifiable { case save, edit; var id: String { rawValue } }

        let model: SQLModel
        @State private var sheet: Sheet?

        var body: some View {
            Menu("Queries") {
                ForEach(model.queries.queries) { query in Button(query.name) { model.use(query) } }
                Divider()
                Button("Save Query…") { sheet = .save }.disabled(model.text.allSatisfy(\.isWhitespace))
                Button("Rename or Delete…") { sheet = .edit }.disabled(model.queries.queries.isEmpty)
                Menu("Use Queries of Another File") {
                    ForEach(model.queries.others) { other in Button(other.title) { Task { await model.queries.attach(other.id) } } }
                }
                .disabled(model.queries.others.isEmpty)
                Divider()
                Button("Copy as DevDraw Query") { model.copyAsDevDrawQuery() }
            }
            .fixedSize()
            .disabled(model.isRunning)
            .accessibilityIdentifier("queries")
            .sheet(item: $sheet) { sheet in
                Group {
                    switch sheet {
                    case .save: SaveQueryView(model: model)
                    case .edit: EditQueriesView(queries: model.queries)
                    }
                }
                .devStyle(AppStyle.store, requested: nil)
            }
        }
    }

    extension QueryCollection {
        /// The name of its file, and where that was last.
        var title: String {
            guard let place = file.places.last else { return file.name }
            let parts = place.split(separator: ":", maxSplits: 1)
            return "\(file.name) — \(parts.count == 2 ? "\(parts[0] == "home" ? "~" : "\(parts[0]):")/\(parts[1])" : place)"
        }
    }

    /// What the user has to know or decide about the saved queries. Takes no space otherwise.
    struct SavedQueriesNotice: View {
        @Environment(\.dsTheme) private var theme
        let queries: SavedQueriesModel

        var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                if !queries.candidates.isEmpty {
                    HStack {
                        Text("Do these saved queries belong to this file?")
                        Menu("Choose") {
                            ForEach(queries.candidates) { candidate in Button(candidate.title) { Task { await queries.attach(candidate.id) } } }
                        }
                        .fixedSize()
                        Button("None of Them") { Task { await queries.attachNone() } }
                    }
                }
                if let problem = queries.problem { Text(problem).foregroundStyle(theme.color("error")).textSelection(.enabled) }
                if queries.cloud == .unavailable, !queries.queries.isEmpty {
                    Text("iCloud is not available. Saved queries are kept on this Mac, and go to iCloud when it is back.").foregroundStyle(theme.color("muted"))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.bottom, isEmpty ? 0 : 6)
        }

        private var isEmpty: Bool {
            queries.candidates.isEmpty && queries.problem == nil && !(queries.cloud == .unavailable && !queries.queries.isEmpty)
        }
    }

    private struct SaveQueryView: View {
        @Environment(\.dsTheme) private var theme
        @Environment(\.dismiss) private var dismiss
        let model: SQLModel
        @State private var name = ""

        var body: some View {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines), isKnown = model.queries.queries.contains { $0.name == trimmed }
            VStack(alignment: .leading, spacing: 12) {
                Text("Save Query").font(theme.uiFont.bold())
                TextField("Name", text: $name)
                Text(isKnown ? "The query with this name is replaced." : "It is saved for this file. The file itself is not changed.")
                    .foregroundStyle(theme.color("muted"))
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(isKnown ? "Replace" : "Save") { dismiss(); Task { await model.save(as: trimmed) } }
                        .keyboardShortcut(.defaultAction).disabled(trimmed.isEmpty)
                }
            }
            .font(theme.uiFont)
            .padding()
            .frame(width: 420)
            .onAppear { name = model.usedName ?? "" }
        }
    }

    private struct EditQueriesView: View {
        @Environment(\.dsTheme) private var theme
        @Environment(\.dismiss) private var dismiss
        let queries: SavedQueriesModel
        @State private var renamed: SavedQuery?
        @State private var deleted: SavedQuery?
        @State private var name = ""
        @State private var problem: String?

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                Text("Saved Queries").font(theme.uiFont.bold())
                List(queries.queries) { query in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(query.name)
                            Text(query.sql).font(theme.monoFont).foregroundStyle(theme.color("muted")).lineLimit(3)
                        }
                        Spacer()
                        Button("Rename…") { name = query.name; renamed = query }
                        Button("Delete…") { deleted = query }
                    }
                }
                if let problem { Text(problem).foregroundStyle(theme.color("error")) }
                HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
            }
            .font(theme.uiFont)
            .padding()
            .frame(minWidth: 560, minHeight: 320)
            .alert("Rename Query", isPresented: isSet($renamed), presenting: renamed) { query in
                TextField("Name", text: $name)
                Button("Rename") { Task { problem = await queries.rename(query, to: name) ? nil : "Another query is called “\(name)”." } }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Delete “\(deleted?.name ?? "")”?", isPresented: isSet($deleted), presenting: deleted) { query in
                Button("Delete", role: .destructive) { Task { await queries.delete(query) } }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text("It is deleted on all your devices.") }
        }

        private func isSet(_ query: Binding<SavedQuery?>) -> Binding<Bool> {
            Binding { query.wrappedValue != nil } set: { if !$0 { query.wrappedValue = nil } }
        }
    }
#endif
