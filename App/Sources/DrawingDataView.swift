import DevDataDrawings
import DevStyleKit
import SwiftUI

/// What can be done with a drawing apart from looking at it.
struct DrawingActions {
    let openFile: (DrawingData.LinkedFile) -> Void
    /// Without a query it makes a new one. Only the Mac app can edit and remove.
    var edit: ((DrawingData.LinkedFile, DrawingData.Query?) -> Void)?
    var remove: ((DrawingData.LinkedFile, DrawingData.Query) -> Void)?
}

/// Lists the linked files of a drawing and their queries, each with a button that copies the query for use in DevDraw.
struct DrawingDataView: View {
    @Environment(\.dsTheme) private var theme
    let drawing: DrawingData
    var actions: DrawingActions?

    var body: some View {
        if drawing.files.isEmpty {
            Text("This drawing has no linked data files.").foregroundStyle(theme.color("muted"))
        } else {
            List(drawing.files) { file in
                Section {
                    if file.queries.isEmpty { Text("No queries").foregroundStyle(theme.color("muted")) }
                    ForEach(file.queries) { query in
                        QueryRow(
                            query: query,
                            edit: actions?.edit.map { edit in { edit(file, query) } },
                            remove: actions?.remove.map { remove in { remove(file, query) } },
                        )
                    }
                } header: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(file.alias).font(theme.uiFont.bold()).foregroundStyle(theme.color("fg"))
                            Text(file.path).font(theme.uiFont).foregroundStyle(theme.color("muted")).textSelection(.enabled)
                        }
                        Spacer()
                        if let actions {
                            Button("Open File") { actions.openFile(file) }
                            if let edit = actions.edit { Button("New Query…") { edit(file, nil) } }
                        }
                    }
                    .textCase(nil)
                }
                .listRowBackground(theme.color("panel"))
            }
            .font(theme.uiFont)
            .scrollContentBackground(.hidden)
        }
    }
}

private struct QueryRow: View {
    @Environment(\.dsTheme) private var theme
    @State private var copies = 0
    @State private var isCopied = false
    let query: DrawingData.Query
    var edit: (() -> Void)?
    var remove: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(query.table.isEmpty ? query.name : "\(query.name) · table \(query.table)")
                Text(query.text).font(theme.monoFont).textSelection(.enabled)
                Text(query.result.map { "= \($0)" } ?? "No match").foregroundStyle(theme.color("muted")).lineLimit(2).textSelection(.enabled)
                if let problem = query.problem { Text(problem).foregroundStyle(theme.color("error")) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(isCopied ? "Copied" : "Copy as DevDraw Query", systemImage: isCopied ? "checkmark" : "doc.on.doc", action: copy)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .disabled(query.devDrawText == nil)
                .help("Copy as DevDraw Query")
            if let edit { Button("Edit Query…", systemImage: "pencil", action: edit).labelStyle(.iconOnly).buttonStyle(.borderless).help("Edit Query…") }
            if let remove { Button("Remove Query…", systemImage: "trash", action: remove).labelStyle(.iconOnly).buttonStyle(.borderless).help("Remove Query…") }
        }
        .padding(.vertical, 3)
        .contextMenu {
            Button("Copy as DevDraw Query", action: copy).disabled(query.devDrawText == nil)
            if let edit { Button("Edit Query…", action: edit) }
            if let remove { Button("Remove Query…", action: remove) }
        }
        .task(id: copies) {
            guard copies > 0 else { return }
            isCopied = true
            // Cancelled by the next copy, which shows the mark again.
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            isCopied = false
        }
    }

    private func copy() {
        guard let text = query.devDrawText else { return }
        Clipboard.copy(text)
        copies += 1
    }
}

@MainActor
enum Clipboard {
    static func copy(_ text: String) {
        #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        #else
            UIPasteboard.general.string = text
        #endif
    }
}
