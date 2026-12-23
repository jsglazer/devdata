@testable import DevData
import DevDataCore
import DevDataFiles
import DevDataSamples
import DevStyleKit
import SwiftUI
import Testing

extension ViewerModel {
    /// Does not touch the app's own folders or the list of recent files.
    static func testing() -> ViewerModel {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        return ViewerModel(surroundings: .init(storage: AppFolders(folder), now: { Date(timeIntervalSince1970: 0) }), prompts: TestPrompts())
    }
}

/// Scrolls the real grid through 1 million rows and checks that each visible row is the right one in the right place.
@MainActor @Suite(.serialized)
struct GridTests {
    static let rowCount = 1_000_000
    private static let file: Result<DataFile, any Error> = Result {
        // Short rows, so that making them does not dominate the test. The first column is the row's number.
        var bytes = Array("id,name\n".utf8)
        for row in 1 ... rowCount { bytes += "\(row),r\(row)\n".utf8 }
        return try DataFile(bytes: bytes, options: .init(kind: .csv))
    }

    private let theme = DSTheme.builtinDefault(.light)
    private let stops = [0, 1, 4321, 262_144, 499_999, 777_777, 999_990, 999_999, 500_000, 0, 999_999]

    #if os(macOS)
        @Test func everyVisibleRowIsRight() throws {
            let file = try Self.file.get()
            let controller = GridController()
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = controller.scrollView
            let editor = FileEditor(testing: file)
            controller.show(editor, theme: theme, jump: nil)
            for stop in stops {
                controller.show(editor, theme: theme, jump: GridJump(row: stop))
                window.contentView?.layoutSubtreeIfNeeded()
                let visible = controller.table.rows(in: controller.table.visibleRect)
                #expect(visible.contains(stop))
                for row in visible.location ..< NSMaxRange(visible) {
                    for (column, expected) in ["\(row + 1)", "\(row + 1)", "r\(row + 1)"].enumerated() {
                        let cell = controller.table.view(atColumn: column, row: row, makeIfNecessary: true) as? NSTableCellView
                        #expect(cell?.textField?.stringValue == expected)
                        let place = cell.map { $0.convert($0.bounds, to: controller.table) } ?? .zero
                        #expect(abs(place.midY - controller.table.rect(ofRow: row).midY) < 1)
                    }
                }
            }
            #expect(abs(controller.table.visibleRect.maxY - controller.table.bounds.maxY) < 2, "The last row is the end of the table")
            // For looking at: what the last rows are drawn like.
            let view = controller.scrollView
            let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: image)
            try Attachment.record(Array(#require(image.representation(using: .png, properties: [:]))), named: "last-rows.png")
        }
    #else
        @Test func everyVisibleRowIsRight() throws {
            let file = try Self.file.get()
            let rows = GridRows(FileEditor(testing: file)), view = GridScrollView()
            let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
            window.addSubview(view)
            view.frame = window.bounds
            window.isHidden = false
            view.show(rows, theme: theme)
            for stop in stops {
                view.show(rows, theme: theme, jumps: [GridJump(row: stop)])
                view.layoutIfNeeded()
                view.rows.layoutIfNeeded()
                let cells = view.rows.visibleCells.compactMap { $0 as? RowCell }
                #expect(cells.contains { $0.row == stop })
                let height = view.rows.contentSize.height / CGFloat(Self.rowCount)
                #expect(CGFloat(cells.count) >= (view.rows.bounds.height / height).rounded(.down))
                for cell in cells {
                    #expect(view.rows.indexPath(for: cell)?.item == cell.row)
                    #expect(abs(cell.frame.minY - CGFloat(cell.row) * height) < 0.01)
                    #expect(cell.accessibilityLabel == "Row \(cell.row + 1): id \(cell.row + 1), name r\(cell.row + 1)")
                }
            }
            #expect(abs(view.rows.bounds.maxY - view.rows.contentSize.height) < 1, "The last row is the end of the table")
        }
    #endif

    @Test func aNewFileStartsAtTheTopAndReplacesTheColumns() throws {
        let small = try DataFile(bytes: Array("x,y,z\n1,2,3\n".utf8), options: .init(kind: .csv))
        #if os(macOS)
            let controller = GridController()
            try controller.show(FileEditor(testing: Self.file.get()), theme: theme, jump: nil)
            controller.show(FileEditor(testing: small), theme: theme, jump: nil)
            #expect(controller.table.tableColumns.map(\.title) == ["#", "x", "y", "z"])
            #expect(controller.table.numberOfRows == 1)
        #else
            let view = GridScrollView()
            view.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
            try view.show(GridRows(FileEditor(testing: Self.file.get())), theme: theme, jumps: [GridJump(row: 999_999)])
            view.show(GridRows(FileEditor(testing: small)), theme: theme)
            view.layoutIfNeeded()
            #expect(view.rows.contentOffset == .zero)
            #expect(view.rows.numberOfItems(inSection: 0) == 1)
        #endif
    }

    @Test func aDrawingOpensAsAListOfItsData() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "Plan.devdraw")
        let data = #"[{"alias": "a", "path": "a.csv", "queries": [{"name": "q", "query": "x SORT y"}]}]"#
        try Data(#"{"format": "devdraw", "version": 1, "pages": [{"id": "p", "objects": []}], "data": \#(data)}"#.utf8).write(to: url)
        let model = ViewerModel.testing()
        model.open(url)
        for _ in 0 ..< 2000 { if case .loading = model.state { try await Task.sleep(for: .milliseconds(5)) } }
        guard case let .drawing(drawing) = model.state else { Issue.record("\(model.state)"); return }
        #expect(drawing.name == "Plan.devdraw")
        #expect(drawing.data.files.first?.queries.first?.devDrawText == "x SORT y")
        #if os(macOS)
            // For looking at: the list, and the version at the bottom right.
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let view = NSHostingView(rootView: ViewerScreen(model: model).devStyle(AppStyle.store, requested: nil))
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(500))
            let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: image)
            try Attachment.record(Array(#require(image.representation(using: .png, properties: [:]))), named: "drawing.png")
        #endif
    }

    @Test func aTestFileOpensAndCanBeCancelled() async throws {
        let model = ViewerModel.testing()
        model.openSample(.json, rows: 2000)
        for _ in 0 ..< 2000 { if case .loading = model.state { try await Task.sleep(for: .milliseconds(5)) } }
        guard case let .shown(opened) = model.state else { Issue.record("\(model.state)"); return }
        #expect(opened.file.rowCount == 2000 && opened.file.columns == SampleFile.columns)

        model.openSample(.csv)
        model.cancel()
        for _ in 0 ..< 2000 { if case .loading = model.state { try await Task.sleep(for: .milliseconds(5)) } }
        guard case .empty = model.state else { Issue.record("Not cancelled"); return }
    }
}
