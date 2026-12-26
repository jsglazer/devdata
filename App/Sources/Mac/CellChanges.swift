#if os(macOS)
    import DevDataCore
    import Foundation

    /// Selected cells: in the rows on screen, and in columns that lie side by side.
    struct CellSelection {
        let rows: IndexSet
        let columns: Range<Int>
        /// Whether rows were selected and not cells.
        let isWholeRows: Bool
    }

    /// Changes to many cells of the table. The iPhone and iPad app has none of this.
    extension FileEditor {
        private struct CellsMessage: UserProblem { let message: String }

        func copiedText(_ cells: CellSelection) -> (plain: String, exact: String) {
            let rows = cells.rows.map(row), file = session.current
            return (CellText.plain(rows, columns: cells.columns, of: file), CellText.exact(rows, columns: cells.columns, of: file))
        }

        func clear(_ cells: CellSelection) -> Bool {
            changeCells(in: cells.rows) { session, rows throws(CellsProblem) in try session.clearCells(of: rows, columns: cells.columns) }
        }

        /// Pastes from the first selected cell on. A selection that holds the copied cells several times is filled with them.
        /// Returns the cells that were pasted into, or nil if nothing was; the user is told why.
        func paste(_ copied: [[String?]], into cells: CellSelection) -> (rows: Range<Int>, columns: Range<Int>)? {
            guard finishTyping(), let first = cells.rows.first, let height = copied.first.map({ _ in copied.count }),
                  let width = copied.map(\.count).max(), width > 0 else { return nil }
            let isOneBlock = cells.rows.count == (cells.rows.last ?? first) - first + 1
            var target = (rows: isOneBlock ? cells.rows.count : 1, columns: cells.columns.count)
            // One value pasted on a selected row belongs in its first cell and not in all of them.
            if !target.rows.isRepeat(of: height) || !target.columns.isRepeat(of: width) || (cells.isWholeRows && width != target.columns) { target = (1, 1) }
            let rows = first ..< first + max(target.rows, height), columns = cells.columns.lowerBound ..< cells.columns.lowerBound + max(target.columns, width)
            guard rows.upperBound <= shownCount, columns.upperBound <= session.current.columnCount else {
                message = "Nothing was pasted. The copied cells take up \(height.formatted()) \(height == 1 ? "row" : "rows") and "
                    + "\(width.formatted()) \(width == 1 ? "column" : "columns"), and from the selected cell on there is not that much room in the table."
                return nil
            }
            let isDone = changeCells(in: IndexSet(integersIn: rows)) { session, rows throws(CellsProblem) in
                try session.setCells(of: rows, columns: columns) { row, column in
                    let line = copied[row % height], place = (column - columns.lowerBound) % width
                    return place < line.count ? line[place] : ""
                }
            }
            return isDone ? (rows, columns) : nil
        }

        /// Copies the first selected row or column into the others. A single one gets what is above it or to its left.
        /// Returns false if there is nothing to copy from.
        func fill(_ cells: CellSelection, isDown: Bool) -> Bool {
            guard finishTyping(), let first = cells.rows.first else { return false }
            if isDown {
                let isSingle = cells.rows.count == 1
                guard !isSingle || (first > 0 && !cells.isWholeRows) else { return false }
                let source = row(isSingle ? first - 1 : first)
                _ = changeCells(in: isSingle ? cells.rows : cells.rows.subtracting([first])) { session, rows throws(CellsProblem) in
                    try session.fillDown(from: source, to: rows, columns: cells.columns)
                }
            } else {
                let isSingle = cells.columns.count == 1, column = cells.columns.lowerBound
                guard !cells.isWholeRows, !isSingle || column > 0 else { return false }
                _ = changeCells(in: cells.rows) { session, rows throws(CellsProblem) in
                    try session.fillRight(from: isSingle ? column - 1 : column, to: isSingle ? cells.columns : cells.columns.dropFirst(), of: rows)
                }
            }
            return true
        }

        /// All cells are changed, or none. Then the user is told which one could not be.
        /// The rows are looked up first, because nothing else can use the session while it changes.
        private func changeCells(in indexes: IndexSet, _ body: (inout EditSession, [RowID]) throws(CellsProblem) -> Void) -> Bool {
            guard finishTyping() else { return false }
            let rows = indexes.map(row)
            return change { session throws -> Bool in
                do throws(CellsProblem) {
                    try body(&session, rows)
                    return true
                } catch {
                    let file = session.current
                    let number = (0 ..< file.rowCount).first { file.row(at: $0) == error.row }.map { "Row \(($0 + 1).formatted()), " } ?? ""
                    throw CellsMessage(message: "Nothing was changed. \(number)“\(file.columns[error.column])”: \(error.problem.message)")
                }
            } != nil
        }
    }

    private extension Int {
        /// Whether copied cells fill this many selected ones evenly. A single one is only where they begin.
        func isRepeat(of size: Int) -> Bool { self == 1 || self % size == 0 }
    }
#endif
