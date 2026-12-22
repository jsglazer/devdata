import DevDataCore
import DevDataDrawings
import DevDataFiles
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

    init(model: ViewerModel = ViewerModel()) { _model = State(initialValue: model) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                StatusBar(state: model.state)
            }
            .background(theme.color("bg"))
            .foregroundStyle(theme.color("fg"))
            .navigationTitle(title)
            .toolbar { toolbar }
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
        }
        .fileImporter(isPresented: $picks, allowedContentTypes: Self.types) { result in
            // A failure here means that the user closed the panel or the system has already said why.
            if case let .success(url) = result { model.open(url) }
        }
        #if os(iOS)
        .sheet(isPresented: $showsSettings) {
            Form { DSStyleSettingsSection(store: AppStyle.store, appName: "DevData") }.devStyle(AppStyle.store, requested: nil)
        }
        #endif
    }

    private var title: String {
        switch model.state {
        case let .shown(opened): opened.name
        case let .drawing(name, _): name
        default: "DevData"
        }
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .empty:
            Text("Open a CSV, JSON or JSONC file, or a DevDraw drawing.").foregroundStyle(theme.color("muted"))
        case let .loading(message):
            VStack(spacing: 12) {
                ProgressView(message)
                Button("Cancel") { model.cancel() }
            }
        case let .shown(opened) where opened.file.hasTable:
            GridView(file: opened.file, theme: theme, jump: jump)
        case .shown:
            Text("This JSON file has no list of objects to show as a table.").foregroundStyle(theme.color("muted"))
        case let .drawing(_, drawing):
            DrawingDataView(drawing: drawing)
        case let .choosingEncoding(url, candidates):
            VStack(spacing: 12) {
                Text(OpenProblem.encodingUnclear(candidates).message)
                ForEach(candidates, id: \.self) { encoding in Button(encoding.rawValue) { model.open(url, encoding: encoding) } }
            }
            .padding()
        case let .failed(message):
            Text(message).foregroundStyle(theme.color("error")).textSelection(.enabled).padding()
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if case let .shown(opened) = model.state, opened.file.rowCount > 0 {
                Button("First Row", systemImage: "arrow.up.to.line") { jump = GridJump(row: 0) }.help("First Row")
                Button("Last Row", systemImage: "arrow.down.to.line") { jump = GridJump(row: opened.file.rowCount - 1) }.help("Last Row")
            }
            // For the scrolling test of milestone 1.
            Menu("Test Files", systemImage: "testtube.2") {
                Button("1 Million Rows, CSV") { model.openSample(.csv) }
                Button("1 Million Rows, JSON") { model.openSample(.json) }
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
    let state: ViewerModel.State

    private static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String

    var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: 12) {
            Text(text)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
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

    private var text: String {
        switch state {
        case let .shown(opened) where opened.file.hasTable: Self.text(opened)
        case let .drawing(_, drawing): Self.text(drawing)
        default: ""
        }
    }

    private static func text(_ drawing: DrawingData) -> String {
        let files = drawing.files.count, queries = drawing.files.map(\.queries.count).reduce(0, +)
        return "\(files) linked \(files == 1 ? "file" : "files") · \(queries) \(queries == 1 ? "query" : "queries")"
    }

    /// Size, encoding, and how long opening took.
    private static func text(_ opened: ViewerModel.Opened) -> String {
        let file = opened.file
        var parts = ["\(file.rowCount.formatted()) rows × \(file.columns.count) columns", file.encoding.rawValue]
        parts.append("\(file.bytes.count.formatted(.byteCount(style: .file))) opened in \(opened.seconds.formatted(.number.precision(.fractionLength(2)))) s")
        if let memory = opened.memory {
            parts.append("memory \(memory.now.formatted(.byteCount(style: .memory))), peak \(memory.peak.formatted(.byteCount(style: .memory)))")
        }
        return parts.joined(separator: " · ")
    }
}
