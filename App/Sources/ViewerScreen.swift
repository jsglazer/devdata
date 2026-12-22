import DevDataCore
import DevDataFiles
import DevStyleKit
import SwiftUI
import UniformTypeIdentifiers

struct ViewerScreen: View {
    @Environment(\.dsTheme) private var theme
    @State private var model = ViewerModel()
    @State private var picks = false
    @State private var jump: GridJump?
    @State private var showsSettings = false

    private static let types: [UTType] = [.commaSeparatedText, .json] + [UTType(filenameExtension: "jsonc")].compactMap(\.self)

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        if case let .shown(opened) = model.state { opened.name } else { "DevData" }
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .empty:
            Text("Open a CSV, JSON or JSONC file.").foregroundStyle(theme.color("muted"))
        case let .loading(message):
            VStack(spacing: 12) {
                ProgressView(message)
                Button("Cancel") { model.cancel() }
            }
        case let .shown(opened) where opened.file.hasTable:
            VStack(spacing: 0) {
                GridView(file: opened.file, theme: theme, jump: jump)
                StatusLine(opened: opened)
            }
        case .shown:
            Text("This JSON file has no list of objects to show as a table.").foregroundStyle(theme.color("muted"))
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

/// Size, encoding, and how long opening took.
private struct StatusLine: View {
    @Environment(\.dsTheme) private var theme
    let opened: ViewerModel.Opened

    var body: some View {
        Text(text)
            .font(theme.uiFont)
            .foregroundStyle(theme.color("muted"))
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(theme.color("panel"))
            .accessibilityIdentifier("status")
    }

    private var text: String {
        let file = opened.file
        var parts = ["\(file.rowCount.formatted()) rows × \(file.columns.count) columns", file.encoding.rawValue]
        parts.append("\(file.bytes.count.formatted(.byteCount(style: .file))) opened in \(opened.seconds.formatted(.number.precision(.fractionLength(2)))) s")
        if let memory = opened.memory {
            parts.append("memory \(memory.now.formatted(.byteCount(style: .memory))), peak \(memory.peak.formatted(.byteCount(style: .memory)))")
        }
        return parts.joined(separator: " · ")
    }
}
