#if os(macOS)
    import AppKit
    import DevStyleKit

    /// The text view that opens over a cell. It holds the value's exact text, with line breaks, and never "improves" what is typed.
    /// Return and Tab take the value over, Option-Return makes a line break, and Escape leaves the value as it was.
    @MainActor
    final class CellTyping: NSObject, NSTextViewDelegate {
        enum Move { case stay, next, previous }

        let textView = TypingView()
        private let scrollView = NSScrollView()
        private weak var table: NSTableView?
        /// What the text view made of the value. If it is still the same, the user changed nothing.
        private let start: String
        private let commit: (String) -> Bool
        private let onClose: (Move) -> Void
        private let undo = UndoManager()
        private var isClosed = false

        init(_ text: String, over cell: NSRect, in table: NSTableView, theme: DSTheme, commit: @escaping (String) -> Bool, onClose: @escaping (Move) -> Void) {
            self.table = table
            self.commit = commit
            self.onClose = onClose
            let font = theme.platformFont("ui-font", sizeToken: "ui-size")
            textView.isRichText = false
            textView.allowsUndo = true
            textView.isAutomaticQuoteSubstitutionEnabled = false
            textView.isAutomaticDashSubstitutionEnabled = false
            textView.isAutomaticTextReplacementEnabled = false
            textView.isAutomaticSpellingCorrectionEnabled = false
            textView.isAutomaticDataDetectionEnabled = false
            textView.isAutomaticLinkDetectionEnabled = false
            textView.isContinuousSpellCheckingEnabled = false
            textView.isGrammarCheckingEnabled = false
            textView.smartInsertDeleteEnabled = false
            textView.inlinePredictionType = .no
            textView.font = font
            textView.textColor = theme.platformColor("fg")
            textView.insertionPointColor = theme.platformColor("fg")
            textView.backgroundColor = theme.platformColor("panel")
            textView.string = text
            textView.setAccessibilityLabel("Value")
            start = textView.string
            super.init()

            // Long values and values with line breaks get more room.
            let line = ceil(font.ascender - font.descender + font.leading)
            let isLong = text.utf8.contains { $0 == 0x0A || $0 == 0x0D } || (text as NSString).size(withAttributes: [.font: font]).width > cell.width - 12
            var frame = cell
            if isLong {
                frame.size = NSSize(width: max(cell.width, 320), height: max(cell.height, line * 7))
                frame.origin.x = max(0, min(frame.minX, table.bounds.maxX - frame.width))
                frame.origin.y = max(0, min(frame.minY, table.bounds.maxY - frame.height))
            }
            textView.textContainerInset = NSSize(width: 0, height: max(0, (cell.height - line) / 2 - 1))
            textView.minSize = NSSize(width: 0, height: frame.height)
            textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            textView.isVerticallyResizable = true
            textView.autoresizingMask = [.width]
            textView.frame = NSRect(origin: .zero, size: frame.size)
            scrollView.frame = frame
            scrollView.borderType = .noBorder
            scrollView.hasVerticalScroller = isLong
            scrollView.wantsLayer = true
            scrollView.layer?.borderWidth = 2
            scrollView.layer?.borderColor = theme.platformColor("accent").cgColor
            scrollView.documentView = textView
            textView.delegate = self
            textView.onLeave = { [weak self] in self?.finish(returnsFocus: false) ?? true }
            table.addSubview(scrollView)
            table.window?.makeFirstResponder(textView)
            textView.selectAll(nil)
        }

        /// Takes the value over and closes. Returns false if it was refused; then it stays open with what was typed.
        func finish() -> Bool { finish(returnsFocus: true) }

        private func finish(returnsFocus: Bool, move: Move = .stay) -> Bool {
            guard !isClosed else { return true }
            // An unfinished character of an input method belongs to the text.
            textView.unmarkText()
            let new = textView.string
            guard new.utf16.elementsEqual(start.utf16) || commit(new) else { return false }
            close(returnsFocus: returnsFocus, move: move)
            return true
        }

        /// Closes without taking the value over.
        func close() { close(returnsFocus: true, move: .stay) }

        private func close(returnsFocus: Bool, move: Move) {
            guard !isClosed else { return }
            isClosed = true
            if returnsFocus { table?.window?.makeFirstResponder(table) }
            scrollView.removeFromSuperview()
            onClose(move)
        }

        func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline): _ = finish()
            case #selector(NSResponder.insertNewlineIgnoringFieldEditor): view.insertText("\n", replacementRange: view.selectedRange())
            case #selector(NSResponder.insertTab): _ = finish(returnsFocus: true, move: .next)
            case #selector(NSResponder.insertBacktab): _ = finish(returnsFocus: true, move: .previous)
            case #selector(NSResponder.cancelOperation): close()
            default: return false
            }
            return true
        }

        /// Its own undo steps, which end with the typing.
        func undoManager(for _: NSTextView) -> UndoManager? { undo }
    }

    final class TypingView: NSTextView {
        /// Returns false to keep the focus here.
        var onLeave: () -> Bool = { true }

        override func resignFirstResponder() -> Bool { onLeave() && super.resignFirstResponder() }
    }
#endif
