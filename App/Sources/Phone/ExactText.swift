#if os(iOS)
    import DevStyleKit
    import SwiftUI
    import UIKit

    /// Text that is never "improved": the system's curly quotes, dashes and corrections would change data and make SQL invalid.
    struct ExactTextView: UIViewRepresentable {
        @Binding var text: String
        let theme: DSTheme
        let label: String
        var isEditable = true
        var getsFocus = false

        func makeCoordinator() -> Coordinator { Coordinator($text) }

        func makeUIView(context: Context) -> FocusingTextView {
            let view = FocusingTextView()
            view.typesExactly()
            view.getsFocus = getsFocus
            view.delegate = context.coordinator
            view.accessibilityLabel = label
            view.alwaysBounceVertical = true
            return view
        }

        func updateUIView(_ view: FocusingTextView, context: Context) {
            context.coordinator.binding = $text
            context.coordinator.show(text, in: view)
            view.isEditable = isEditable
            view.font = theme.platformFont("mono-font", sizeToken: "ui-size")
            view.textColor = theme.platformColor("fg")
            view.tintColor = theme.platformColor("accent")
            view.backgroundColor = theme.platformColor("bg")
        }

        @MainActor
        final class Coordinator: NSObject, UITextViewDelegate {
            var binding: Binding<String>
            private var known: String?
            private var original = ""
            /// What the text view made of the original. While it holds that, the user has changed nothing.
            private var start = ""

            init(_ binding: Binding<String>) { self.binding = binding }

            func show(_ text: String, in view: UITextView) {
                if let known, known.utf16.elementsEqual(text.utf16) { return }
                view.text = text
                original = text
                start = view.text
                known = text
            }

            func textViewDidChange(_ view: UITextView) {
                let new: String = view.text.utf16.elementsEqual(start.utf16) ? original : view.text
                known = new
                binding.wrappedValue = new
            }
        }
    }

    /// Opens the keyboard as soon as it is on screen.
    final class FocusingTextView: UITextView {
        var getsFocus = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard getsFocus, window != nil else { return }
            getsFocus = false
            becomeFirstResponder()
            selectAll(nil)
        }

        func typesExactly() {
            autocorrectionType = .no
            autocapitalizationType = .none
            spellCheckingType = .no
            smartQuotesType = .no
            smartDashesType = .no
            smartInsertDeleteType = .no
            inlinePredictionType = .no
            mathExpressionCompletionType = .no
            writingToolsBehavior = .none
            dataDetectorTypes = []
        }
    }

    /// One line of exact text, for the filter.
    struct ExactField: UIViewRepresentable {
        @Binding var text: String
        let prompt: String
        let theme: DSTheme

        func makeCoordinator() -> Coordinator { Coordinator($text) }

        func makeUIView(context: Context) -> UITextField {
            let field = UITextField()
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
            field.spellCheckingType = .no
            field.smartQuotesType = .no
            field.smartDashesType = .no
            field.smartInsertDeleteType = .no
            field.inlinePredictionType = .no
            field.mathExpressionCompletionType = .no
            field.writingToolsBehavior = .none
            field.returnKeyType = .search
            field.clearButtonMode = .always
            field.borderStyle = .roundedRect
            field.placeholder = prompt
            field.accessibilityIdentifier = "filter"
            field.delegate = context.coordinator
            field.addTarget(context.coordinator, action: #selector(Coordinator.changed), for: .editingChanged)
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            field.setContentHuggingPriority(.required, for: .vertical)
            return field
        }

        func updateUIView(_ field: UITextField, context: Context) {
            context.coordinator.binding = $text
            if field.text != text { field.text = text }
            field.font = theme.platformFont("mono-font", sizeToken: "ui-size")
            field.textColor = theme.platformColor("fg")
            field.backgroundColor = theme.platformColor("bg")
        }

        @MainActor
        final class Coordinator: NSObject, UITextFieldDelegate {
            var binding: Binding<String>
            init(_ binding: Binding<String>) { self.binding = binding }
            @objc func changed(_ field: UITextField) { binding.wrappedValue = field.text ?? "" }
            func textFieldShouldReturn(_ field: UITextField) -> Bool { field.resignFirstResponder(); return true }
        }
    }
#endif
