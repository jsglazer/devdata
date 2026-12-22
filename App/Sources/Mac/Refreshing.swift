#if os(macOS)
    import DevDataCore
    import DevDataFiles
    import Foundation

    /// One line of the history at the bottom of the window.
    struct ExecutedSQL: Identifiable {
        static let kept = 200

        let id = UUID()
        let time: Date
        let statement: String
        let outcome: String

        /// On one line, as in DevFiles.
        var line: String {
            let parts = Calendar(identifier: .gregorian).dateComponents([.month, .day, .hour, .minute, .second], from: time)
            func two(_ number: Int?) -> String { (number ?? 0).formatted(.number.precision(.integerLength(2)).locale(Locale(identifier: "en_US_POSIX"))) }
            let date = "\(two(parts.month))-\(two(parts.day)) \(two(parts.hour)):\(two(parts.minute)):\(two(parts.second))"
            return "\(date) \(statement.split(whereSeparator: \.isWhitespace).joined(separator: " ")) — \(outcome)"
        }
    }

    extension ViewerModel {
        /// Shows the file as it is on the disk now. Returns false if there is no file.
        @discardableResult
        func refresh() -> Bool {
            switch state {
            case .shown:
                guard let editor else { readAgain(after: nil); return true }
                Task { await refresh(editor) }
            case .drawing, .failed:
                guard url != nil else { return false }
                readAgain(after: nil)
            default: return false
            }
            return true
        }

        /// Unsaved changes are never given up for this.
        func refresh(_ editor: FileEditor) async {
            guard editor.finishTyping(), !editor.isSaving else { return }
            let file = editor.access.url
            do {
                let disk = try await Task.detached(priority: .userInitiated) { try DiskFile(file).contents(memory: SystemMemory.memoryGuard) }.value
                guard self.editor === editor else { return }
                if let disk, disk == editor.onDisk {
                    // Changed values may match the filter now, or no longer.
                    editor.applyFilter()
                } else if disk == nil {
                    editor.message = "“\(editor.name)” is no longer there. The table shows what was read before."
                } else if editor.session.isDirty {
                    editor.message = "“\(editor.name)” was changed by another program, and you have changes that are not saved. "
                        + "Nothing was refreshed. Save to choose which version to keep, or undo your changes and refresh again."
                } else {
                    await editor.release()
                    // Something may have been typed in the meantime.
                    guard self.editor === editor, !editor.session.isDirty, !editor.isSaving else { return }
                    readAgain(after: editor)
                }
            } catch {
                editor.message = (error as? OpenProblem)?.message ?? error.localizedDescription
            }
        }
    }

    extension FileEditor {
        /// Continues with the filter and the SQL pane of the same file before it was read again.
        func takeOver(_ old: FileEditor) {
            sql.takeOver(old.sql)
            show(tree: old.showsTree || !session.current.original.hasTable)
            guard session.current.original.hasTable else { return }
            var choice = old.filter
            if let column = choice.column {
                // The column may be in another place now.
                let name = old.session.current.original.columns[column], columns = session.current.original.columns
                choice.column = columns.indices.contains(column) && columns[column] == name ? column : columns.firstIndex(of: name)
                if choice.column == nil {
                    message = "The column “\(name)” is gone, so the filter was removed."
                    return
                }
            }
            setFilter(choice)
        }
    }
#endif
