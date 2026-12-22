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
            case .shown, .drawing:
                guard let document else { return false }
                Task { await refresh(document) }
            case .failed:
                guard url != nil else { return false }
                readAgain(after: nil)
            default: return false
            }
            return true
        }

        /// Unsaved changes are never given up for this.
        func refresh(_ editor: any OpenDocument) async {
            guard editor.finishTyping(), !editor.isSaving else { return }
            let file = editor.access.url
            do {
                let disk = try await Task.detached(priority: .userInitiated) { try DiskFile(file).contents(memory: SystemMemory.memoryGuard) }.value
                guard document === editor else { return }
                if let disk, disk == editor.onDisk {
                    editor.refreshed()
                } else if disk == nil {
                    editor.message = "“\(editor.name)” is no longer there. This window shows what was read before."
                } else if editor.isDirty {
                    editor.message = "“\(editor.name)” was changed by another program, and you have changes that are not saved. "
                        + "Nothing was refreshed. Save to choose which version to keep, or undo your changes and refresh again."
                } else {
                    await editor.release()
                    // Something may have been typed in the meantime.
                    guard document === editor, !editor.isDirty, !editor.isSaving else { return }
                    readAgain(after: editor as? FileEditor, keepsUnsaved: false)
                }
            } catch {
                editor.message = error.userMessage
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
