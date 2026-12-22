import DevDataCore
import DevDataDrawings
import DevDataFiles
import DevDataSamples
import DevStyleKit
import SwiftUI
import UniformTypeIdentifiers

struct ViewerScreen: View {
    @Environment(\.dsTheme) private var theme
    @State private var model: ViewerModel
    @State private var picks = false
    @State private var jump: GridJump?
    @State private var showsSettings = false

    private static let types: [UTType] = [.commaSeparatedText, .json] + ["jsonc", "devdraw"].compactMap { UTType(filenameExtension: $0) }

    static let windowID = "file"

    init(model: ViewerModel = ViewerModel()) { _model = State(initialValue: model) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                StatusBar(model: model)
            }
            .background(theme.color("bg"))
            .foregroundStyle(theme.color("fg"))
            .navigationTitle(title)
            .toolbar { toolbar }
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
        }
        #if os(macOS)
        .onAppear { IncomingFiles.shared.openWaitingFile(in: model) }
        .background(WindowLink(model: model, isEdited: model.document?.isDirty == true))
        .sheet(item: $model.sheet) { sheet in
            if let document = model.document {
                Group {
                    switch sheet {
                    case .review:
                        if let editor = model.editor { ReviewView(editor: editor) } else if let drawing = model.drawing { DrawingReview(editor: drawing) }
                    case .restore: RestoreView(document: document)
                    }
                }
                .devStyle(AppStyle.store, requested: nil)
            }
        }
        .alert("DevData", isPresented: Binding { model.document?.message != nil } set: { if !$0 { model.document?.closeMessage() } }) {
            Button("OK") {}
            if let copy = model.document?.copy { Button("Show Copy in Finder") { NSWorkspace.shared.activateFileViewerSelecting([copy]) } }
        } message: { Text(model.document?.message ?? "") }
        #endif
            .fileImporter(isPresented: $picks, allowedContentTypes: Self.types) { result in
                // A failure here means that the user closed the panel or the system has already said why.
                guard case let .success(url) = result else { return }
                #if os(macOS)
                    IncomingFiles.shared.receive([url])
                #else
                    model.open(url)
                #endif
            }
        #if os(iOS)
            .sheet(isPresented: $showsSettings) {
                Form { DSStyleSettingsSection(store: AppStyle.store, appName: "DevData") }.devStyle(AppStyle.store, requested: nil)
            }
        #endif
    }

    /// The number of rows on screen, if there is a table.
    private var rowCount: Int? {
        guard case let .shown(opened) = model.state else { return nil }
        #if os(macOS)
            return model.editor.flatMap { $0.showsTree ? nil : $0.shownCount }
        #else
            return opened.file.rowCount
        #endif
    }

    private var title: String {
        switch model.state {
        case let .shown(opened): opened.name
        case let .drawing(opened): opened.name
        default: "DevData"
        }
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .empty:
            VStack {
                Text("Open a CSV, JSON or JSONC file, or a DevDraw drawing.").foregroundStyle(theme.color("muted"))
                #if os(macOS)
                    UnsavedFilesView(storage: model.surroundings.storage)
                #endif
            }
        case let .loading(message):
            VStack(spacing: 12) {
                ProgressView(message)
                Button("Cancel") { model.cancel() }
            }
        case let .shown(opened):
            #if os(macOS)
                if let editor = model.editor { EditorView(editor: editor, jump: jump, focusesFilter: model.filterRequests) }
            #else
                if opened.file.hasTable { GridView(file: opened.file, theme: theme, jump: jump) } else {
                    Text("This JSON file has no list of objects to show as a table.").foregroundStyle(theme.color("muted"))
                }
            #endif
        case let .drawing(opened):
            #if os(macOS)
                if let editor = model.drawing { DrawingEditorView(editor: editor) }
            #else
                DrawingDataView(drawing: opened.data)
            #endif
        case let .choosingEncoding(url, candidates):
            VStack(spacing: 12) {
                Text(OpenProblem.encodingUnclear(candidates).message)
                ForEach(candidates, id: \.self) { encoding in Button(encoding.rawValue) { model.open(url, encoding: encoding) } }
            }
            .padding()
        #if os(macOS)
            case let .unsavedChanges(url): UnsavedChangesView(model: model, url: url)
        #endif
        case let .failed(message):
            Text(message).foregroundStyle(theme.color("error")).textSelection(.enabled).padding()
        }
    }

    private func openSample(_ format: SampleFile.Format) {
        #if os(macOS)
            IncomingFiles.shared.open { $0.openSample(format) }
        #else
            model.openSample(format)
        #endif
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if let rowCount, rowCount > 0 {
                Button("First Row", systemImage: "arrow.up.to.line") { jump = GridJump(row: 0) }.help("First Row")
                Button("Last Row", systemImage: "arrow.down.to.line") { jump = GridJump(row: rowCount - 1) }.help("Last Row")
            }
            // Large files for trying things out.
            Menu("Test Files", systemImage: "testtube.2") {
                Button("1 Million Rows, CSV") { openSample(.csv) }
                Button("1 Million Rows, JSON") { openSample(.json) }
            }
            .help("Test Files")
            #if os(iOS)
                Button("Settings", systemImage: "gearshape") { showsSettings = true }
            #endif
            Button("Open", systemImage: "folder") { picks = true }.keyboardShortcut("o").help("Open")
        }
    }
}

/// What is open on the left, and always the version of the app on the right.
private struct StatusBar: View {
    @Environment(\.dsTheme) private var theme
    let model: ViewerModel

    private static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String

    var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: 12) {
            #if os(macOS)
                if hasHistory { SQLHistory(entries: model.history) }
            #endif
            Text(text)
                .lineLimit(hasHistory ? 3 : 2)
                .frame(maxWidth: hasHistory ? 300 : .infinity, alignment: .leading)
                .accessibilityIdentifier("status")
            if let version = Self.version {
                Text("v\(version)").fixedSize().accessibilityLabel("Version \(version)").accessibilityIdentifier("version")
            }
        }
        .font(theme.uiFont)
        .foregroundStyle(theme.color("muted"))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(theme.color("panel"))
    }

    private var hasHistory: Bool {
        #if os(macOS)
            !model.history.isEmpty
        #else
            false
        #endif
    }

    private var text: String {
        switch model.state {
        case let .shown(opened): text(opened)
        case let .drawing(opened): text(opened)
        default: ""
        }
    }

    private func text(_ opened: ViewerModel.OpenedDrawing) -> String {
        var data = opened.data, parts: [String] = []
        #if os(macOS)
            if let drawing = model.drawing {
                data = drawing.data
                if drawing.isSaving { parts.append("Saving…") } else if drawing.isDirty { parts.append("Edited") }
            }
        #endif
        let files = data.files.count, queries = data.files.map(\.queries.count).reduce(0, +)
        parts += ["\(files) linked \(files == 1 ? "file" : "files")", "\(queries) \(queries == 1 ? "query" : "queries")"]
        return parts.joined(separator: " · ")
    }

    /// Size, encoding, and how long opening took.
    private func text(_ opened: ViewerModel.Opened) -> String {
        let file = opened.file
        var rows = file.rowCount.formatted()
        var parts: [String] = []
        #if os(macOS)
            if let editor = model.editor {
                rows = editor.session.current.rowCount.formatted()
                if editor.isFiltered { rows = "\(editor.shownCount.formatted()) of \(rows)" }
                if editor.isSaving { parts.append("Saving…") } else if editor.session.isDirty { parts.append("Edited") }
            }
        #endif
        if file.hasTable { parts.append("\(rows) rows × \(file.columnCount) columns") }
        parts.append(file.encoding.rawValue)
        parts.append("\(file.bytes.count.formatted(.byteCount(style: .file))) opened in \(opened.seconds.formatted(.number.precision(.fractionLength(2)))) s")
        if let memory = opened.memory {
            parts.append("memory \(memory.now.formatted(.byteCount(style: .memory))), peak \(memory.peak.formatted(.byteCount(style: .memory)))")
        }
        return parts.joined(separator: " · ")
    }
}
