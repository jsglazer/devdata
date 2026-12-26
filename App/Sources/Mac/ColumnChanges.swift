#if os(macOS)
    import DevDataCore

    /// Changes to whole columns of a CSV file. The iPhone and iPad app has none of this.
    extension FileEditor {
        /// Asks for the name first. The place is beside a column and not a number, because the table can change while the question is open.
        func insertColumn(beside neighbour: ColumnID, isAfter: Bool) async {
            guard finishTyping(), !isSaving, session.current.canChangeColumns, let name = await prompts.columnName(),
                  let place = session.current.columnIDs.firstIndex(of: neighbour) else { return }
            changeColumns { try $0.insertColumn(named: name, at: isAfter ? place + 1 : place) }
        }

        func deleteColumn(_ column: ColumnID) {
            changeColumns { session in
                guard let place = session.current.columnIDs.firstIndex(of: column) else { return }
                try session.deleteColumn(at: place)
            }
        }

        /// - Parameter distance: -1 for left and 1 for right.
        func moveColumn(_ column: ColumnID, by distance: Int) {
            changeColumns { session in
                let columns = session.current.columnIDs
                guard let place = columns.firstIndex(of: column), columns.indices.contains(place + distance) else { return }
                try session.moveColumn(from: place, to: place + distance)
            }
        }

        private func changeColumns(_ body: (inout EditSession) throws -> Void) {
            guard finishTyping() else { return }
            let old = session.current.columnIDs
            if change(body) != nil { columnsChanged(from: old) }
        }
    }
#endif
