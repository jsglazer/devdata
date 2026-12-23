#if os(macOS)
    import DevDataCore
    import DevDataDrawings
    import DevDataFiles
    import Foundation

    /// Changes to whole rows, and those of an SQL preview. The iPhone and iPad app can change single values only and has none of this.
    extension FileEditor {
        func deleteRows(_ indexes: IndexSet) {
            guard deleteRows(indexes.map(row)) else { return }
            if let first = indexes.first, shownCount > 0 { jump = GridJump(row: min(first, shownCount - 1), selects: true) }
        }

        func deleteRows(_ rows: [RowID]) -> Bool {
            guard finishTyping(), change({ $0.deleteRows(rows) }) != nil else { return false }
            updateShown { $0.filter(session.current.isPresent) }
            return true
        }

        /// Adds an empty row below another one, or at the end.
        func addRow(below index: Int?) { addRow(after: index.map(row)) }

        func addRow(after given: RowID?) {
            guard finishTyping() else { return }
            let previous = given ?? (shownCount > 0 ? row(shownCount - 1) : nil)
            guard let new = change({ try $0.addRow(after: previous) }) else { return }
            // It is shown even though it does not match the filter. Otherwise it could not be filled in.
            updateShown { rows in
                var rows = rows
                rows.insert(new, at: previous.flatMap(rows.firstIndex).map { $0 + 1 } ?? 0)
                return rows
            }
            jump = index(of: new).map { GridJump(row: $0, selects: true) }
            if showsTree { treeJump = session.current.node(of: new).map { TreeJump(node: $0) } }
        }

        /// Makes the changes of an SQL preview. Returns false if they no longer fit the table.
        func apply(_ proposal: ProposedChanges) -> Bool {
            guard finishTyping(), change({ $0.apply(proposal) }) == true else { return false }
            focusTable()
            if isFiltered { updateShown { $0.filter(session.current.isPresent) }; applyFilter() }
            return true
        }
    }

    /// Changes to the queries of a drawing, which the iPhone and iPad app only shows.
    extension DrawingEditor {
        /// Reads a linked file as it is saved on the disk now.
        func source(of file: DrawingData.LinkedFile) async throws -> LinkedSource {
            let url = try await location(of: file)
            return try await inBackground {
                guard let bytes = try DiskFile(url).contents(memory: SystemMemory.memoryGuard) else { throw CocoaError(.fileReadNoSuchFile) }
                return try LinkedSource(bytes: bytes, path: url.lastPathComponent)
            }
        }

        /// - Parameter source: nil if the linked file cannot be read. Then the old result stays, and the user has seen why.
        func set(_ query: DrawingSession.NewQuery, in alias: String, replacing old: String?, source: LinkedSource?) -> Bool {
            change { try $0.set(query, in: alias, replacing: old, source: source) } != nil
        }

        func removeQuery(_ name: String, in alias: String) { _ = change { try $0.removeQuery(name, in: alias) } }
    }
#endif
