#if os(macOS)
    import AppKit
    import DevDataCore
    import DevDataSQL
    import DevStyleKit
    import SwiftUI

    /// The statement, and below it the rows it found.
    struct SQLPane: View {
        @Environment(\.dsTheme) private var theme
        @Bindable var model: SQLModel
        @State private var showsHelp = false

        var body: some View {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    if model.isRunning {
                        Button("Stop") { model.cancel() }.keyboardShortcut(".", modifiers: .command)
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Run") { model.run() }.keyboardShortcut(.return, modifiers: .command).help("Run the statement (⌘↩)")
                    }
                    SavedQueriesMenu(model: model)
                    Toggle("NA is missing", isOn: Binding { !model.naIsText } set: { model.setNAIsText(!$0) })
                        .help("Whether NA counts as NULL in SQL. Remembered for this file.")
                    Text(model.problem ?? model.status)
                        .foregroundStyle(theme.color(model.problem == nil ? "muted" : "error"))
                        .lineLimit(2).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("sql status")
                    Button("SQL Help", systemImage: "questionmark.circle") { showsHelp = true }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                        .popover(isPresented: $showsHelp) { SQLHelp(names: model.names).devStyle(AppStyle.store, requested: nil) }
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                SavedQueriesNotice(queries: model.queries)
                SQLTextView(text: $model.text, theme: theme).frame(height: 84)
                Divider()
                if let result = model.result {
                    ResultTable(result: result, number: model.resultNumber, theme: theme)
                } else {
                    Text("Works on all rows, also those that the filter hides. UPDATE and DELETE show their changes before anything is changed.")
                        .foregroundStyle(theme.color("muted")).padding().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .font(theme.uiFont)
            .background(theme.color("panel"))
            .task { await model.queries.load() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await model.queries.load() } }
            .sheet(item: $model.preview) { ChangePreview(model: model, preview: $0).devStyle(AppStyle.store, requested: nil) }
        }
    }

    /// The statements that were carried out, at the bottom of the window. The newest one is last; scroll up for the others.
    struct SQLHistory: View {
        @Environment(\.dsTheme) private var theme
        let entries: [ExecutedSQL]

        var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(entries) { entry in
                        Text(entry.line).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                            .help(entry.statement)
                            .contextMenu { Button("Copy Statement") { copy(entry.statement) } }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.bottom)
            .font(theme.monoFont)
            .frame(height: theme.size("ui-size") * 4.2)
            .accessibilityLabel("SQL history")
        }

        private func copy(_ statement: String) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(statement, forType: .string)
        }
    }

    /// Every change of an UPDATE or DELETE, before it is made.
    struct ChangePreview: View {
        @Environment(\.dsTheme) private var theme
        @Environment(\.dismiss) private var dismiss
        let model: SQLModel
        let preview: SQLModel.Preview

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                Text(title).font(theme.uiFont.bold())
                if preview.typeChanges > 0 {
                    Text("\(SQLModel.count(preview.typeChanges, "value")) would get another type. See the Note column.").foregroundStyle(theme.color("error"))
                }
                ForEach(preview.notes, id: \.self) { Text($0).foregroundStyle(theme.color("muted")) }
                ChangeTable(changes: preview.proposal.list, theme: theme)
                HStack {
                    Text("Row numbers are those of the file as it was opened. The file is written only when you save.").foregroundStyle(theme.color("muted"))
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Apply") { model.apply() }.keyboardShortcut(.defaultAction)
                }
            }
            .font(theme.uiFont)
            .padding()
            .frame(minWidth: 820, minHeight: 440)
        }

        private var title: String {
            "\(SQLModel.count(preview.proposal.list.count, "change")) in \(SQLModel.count(preview.proposal.matchedRows, "matching row"))"
        }
    }

    /// The names that can be used, and the rule for comparing.
    private struct SQLHelp: View {
        @Environment(\.dsTheme) private var theme
        let names: SQLNames

        var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Tables and Columns").bold()
                    ForEach(names.tables, id: \.name) { table in
                        Text("\(SQLModel.quoted(table.name)): \(table.columns.map(SQLModel.quoted).joined(separator: ", "))").font(theme.monoFont)
                    }
                    Text("Comparing Values").bold().padding(.top, 6)
                    ForEach(SQL.rule, id: \.self) { Text($0) }
                    Text("Changing Values").bold().padding(.top, 6)
                    Text("In JSON a number stays a number and text stays text where possible. The preview marks every value that would get another type.")
                    Text("A null or missing JSON value gets the type of the other values in its column.")
                    Text("Deleting a JSON row also deletes comments on its line and directly above it.")
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .font(theme.uiFont)
            .frame(width: 460, height: 420)
        }
    }

    /// Plain text for SQL. The system's smart quotes would make a statement invalid.
    struct SQLTextView: NSViewRepresentable {
        @Binding var text: String
        let theme: DSTheme

        func makeCoordinator() -> Coordinator { Coordinator($text) }

        func makeNSView(context: Context) -> NSScrollView {
            let scrollView = NSTextView.scrollablePlainDocumentContentTextView()
            guard let view = scrollView.documentView as? NSTextView else { return scrollView }
            view.isRichText = false
            view.allowsUndo = true
            view.typesExactly()
            view.textContainerInset = NSSize(width: 6, height: 6)
            view.delegate = context.coordinator
            view.setAccessibilityLabel("SQL statement")
            DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
            return scrollView
        }

        func updateNSView(_ scrollView: NSScrollView, context: Context) {
            guard let view = scrollView.documentView as? NSTextView else { return }
            context.coordinator.text = $text
            if view.string != text { view.string = text }
            view.font = theme.platformFont("mono-font", sizeToken: "ui-size")
            view.textColor = theme.platformColor("fg")
            view.insertionPointColor = theme.platformColor("fg")
            view.backgroundColor = theme.platformColor("bg")
        }

        @MainActor
        final class Coordinator: NSObject, NSTextViewDelegate {
            var text: Binding<String>
            init(_ text: Binding<String>) { self.text = text }
            func textDidChange(_ notification: Notification) { if let view = notification.object as? NSTextView { text.wrappedValue = view.string } }
        }
    }

    extension NSTextView {
        /// Turns off everything that "improves" what is typed.
        func typesExactly() {
            isAutomaticQuoteSubstitutionEnabled = false
            isAutomaticDashSubstitutionEnabled = false
            isAutomaticTextReplacementEnabled = false
            isAutomaticSpellingCorrectionEnabled = false
            isAutomaticDataDetectionEnabled = false
            isAutomaticLinkDetectionEnabled = false
            isContinuousSpellCheckingEnabled = false
            isGrammarCheckingEnabled = false
            smartInsertDeleteEnabled = false
            inlinePredictionType = .no
        }
    }

    /// The rows of a SELECT. They cannot be edited, because a result need not be a row of the file.
    struct ResultTable: NSViewRepresentable {
        let result: QueryResult
        let number: Int
        let theme: DSTheme

        func makeCoordinator() -> Source { Source() }

        func makeNSView(context: Context) -> NSScrollView {
            let table = NSTableView()
            table.style = .plain
            table.usesAlternatingRowBackgroundColors = false
            table.columnAutoresizingStyle = .noColumnAutoresizing
            table.gridStyleMask = [.solidVerticalGridLineMask, .solidHorizontalGridLineMask]
            table.intercellSpacing = NSSize(width: 1, height: 1)
            table.allowsColumnReordering = false
            table.dataSource = context.coordinator
            table.delegate = context.coordinator
            table.setAccessibilityLabel("Result")
            let view = NSScrollView()
            view.documentView = table
            view.hasVerticalScroller = true
            view.hasHorizontalScroller = true
            return view
        }

        func updateNSView(_ view: NSScrollView, context: Context) {
            guard let table = view.documentView as? NSTableView else { return }
            context.coordinator.show(result, number: number, theme: theme, in: table)
        }

        @MainActor
        final class Source: NSObject, NSTableViewDataSource, NSTableViewDelegate {
            private var result: QueryResult?
            private var number = 0
            private var theme: DSTheme?

            func show(_ result: QueryResult, number: Int, theme: DSTheme, in table: NSTableView) {
                guard number != self.number || theme != self.theme else { return }
                let isNew = number != self.number
                self.result = result
                self.number = number
                self.theme = theme
                if isNew {
                    for column in table.tableColumns { table.removeTableColumn(column) }
                    for (index, title) in (["#"] + result.columns).enumerated() {
                        let column = NSTableColumn(identifier: .init(String(index - 1)))
                        column.title = title
                        column.width = index == 0 ? GridMetrics.numberWidth : GridMetrics.columnWidth
                        table.addTableColumn(column)
                    }
                }
                table.backgroundColor = theme.platformColor("bg")
                table.styleHeader(theme)
                table.gridColor = theme.platformColor("border")
                table.rowHeight = GridMetrics.rowHeight(fontSize: theme.size("ui-size"))
                table.reloadData()
                if isNew { table.scrollToTop() }
            }

            func numberOfRows(in _: NSTableView) -> Int { result?.rowCount ?? 0 }

            func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
                guard let result, let theme, let index = column.flatMap({ Int($0.identifier.rawValue) }) else { return nil }
                let id = NSUserInterfaceItemIdentifier("result")
                let cell = table.makeView(withIdentifier: id, owner: nil) as? GridCell ?? GridCell(identifier: id)
                let text = index < 0 ? String(row + 1) : result.preview(row: row, column: index)
                cell.show(
                    text ?? "NULL", color: theme.platformColor(index < 0 || text == nil ? "muted" : "fg"),
                    font: theme.platformFont(index < 0 ? "mono-font" : "ui-font", sizeToken: "ui-size"),
                )
                return cell
            }

            func tableView(_: NSTableView, rowViewForRow _: Int) -> NSTableRowView? {
                let view = GridRowView()
                view.color = theme?.platformColor("selection")
                return view
            }
        }
    }
#endif
