#if os(iOS)
    import DevDataCore
    import DevStyleKit
    import Observation
    import SwiftUI

    /// One value that is shown in full and can be typed over. This is the only change that the iPhone and iPad app can make.
    @MainActor @Observable
    final class ValueTyping: Identifiable {
        let title: String
        /// The exact text at the start.
        let start: String
        var text: String
        private(set) var problem: String?
        /// Why the value cannot be changed.
        let refusal: String?
        /// Where the value is in the tree, if it holds others.
        let container: TreeNode?
        @ObservationIgnored private let set: (String) -> Bool
        @ObservationIgnored private weak var editor: FileEditor?

        private init(_ title: String, _ text: String, refusal: String?, container: TreeNode? = nil, editor: FileEditor?, set: @escaping (String) -> Bool) {
            self.title = title
            start = text
            self.text = text
            self.refusal = refusal
            self.container = container
            self.editor = editor
            self.set = set
        }

        /// A cell of the table. The row itself is kept and not its place, because the shown rows can change meanwhile.
        convenience init(_ editor: FileEditor, line: Int, column: Int) {
            let file = editor.session.current, row = editor.row(line), problem = file.problemEditing(row, column: column)
            self.init(
                "\(file.original.columns[column]) · Row \(editor.number(line))", file.text(row, column: column) ?? "", refusal: problem?.message,
                container: problem == .isContainer ? file.node(row, column: column) : nil, editor: editor,
            ) { [weak editor] in editor?.set(row, column: column, to: $0) ?? false }
        }

        /// A simple value of the tree.
        convenience init(_ editor: FileEditor, node: TreeNode, name: String) {
            let file = editor.session.current
            self
                .init(name, file.string(node), refusal: file.problemEditing(node)?.message, editor: editor) { [weak editor] in
                    editor?.set(node, to: $0) ?? false
                }
        }

        /// A value of a result, which need not be a value of the file.
        convenience init(result title: String, _ text: String?) {
            self.init(title, text ?? "NULL", refusal: "This is a result. It cannot be changed here.", editor: nil) { _ in false }
        }

        var isChanged: Bool { refusal == nil && !text.utf16.elementsEqual(start.utf16) }

        /// Takes the text over. Returns false if it was refused; then `problem` says why.
        func commit() -> Bool {
            guard isChanged else { return true }
            if set(text) { return true }
            // The message belongs in the sheet, because an alert would be hidden behind it.
            problem = editor?.message ?? "The value cannot be changed while the file is being saved."
            editor?.closeMessage()
            return false
        }
    }

    /// The value that is open, if any.
    @MainActor @Observable
    final class ValueSheet {
        var open: ValueTyping?

        /// Returns false if the text was refused. Then the sheet stays open.
        func finish() -> Bool {
            guard let open else { return true }
            guard open.commit() else { return false }
            self.open = nil
            return true
        }
    }

    struct ValueView: View {
        @Environment(\.dsTheme) private var theme
        let sheet: ValueSheet
        @Bindable var typing: ValueTyping
        let showInTree: (TreeNode) -> Void

        var body: some View {
            NavigationStack {
                VStack(alignment: .leading, spacing: 10) {
                    if let problem = typing.problem { Text(problem).foregroundStyle(theme.color("error")).accessibilityIdentifier("problem") }
                    if let refusal = typing.refusal, typing.container == nil { Text(refusal).foregroundStyle(theme.color("muted")) }
                    if let node = typing.container {
                        Button("Show in Tree") { sheet.open = nil; showInTree(node) }.buttonStyle(.bordered)
                    }
                    ExactTextView(text: $typing.text, theme: theme, label: "Value", isEditable: typing.refusal == nil, getsFocus: typing.refusal == nil)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .font(theme.uiFont)
                .padding()
                .background(theme.color("panel"))
                .navigationTitle(typing.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if typing.refusal == nil {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { sheet.open = nil } }
                    }
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { _ = sheet.finish() }.keyboardShortcut(.return, modifiers: .command) }
                }
            }
            .presentationDetents([.medium, .large])
            // What was typed is not lost by a swipe.
            .interactiveDismissDisabled(typing.isChanged)
        }
    }
#endif
