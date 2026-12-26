/// One column, whatever its place in the table is now. Columns of the opened file count from 0, inserted ones from -1 downwards.
public struct ColumnID: Hashable, Sendable {
    /// Never used twice in one session.
    public let number: Int

    init(number: Int) { self.number = number }
    init(added index: Int) { number = -1 - index }

    var added: Int? { number < 0 ? -1 - number : nil }
    var isAdded: Bool { number < 0 }
}

/// Inserted, deleted and moved columns. Everywhere else a column is a number: its place in the table as it is now.
extension EditedFile {
    struct AddedColumn: Sendable {
        let name: String
        /// Only the cells that are not empty.
        var cells: [RowID: String] = [:]
    }

    struct ColumnRecord: Codable, Sendable {
        var names: [String]
        /// The cells of each inserted column, by the number of the row.
        var cells: [[Int: String]]
        var order: [Int]
    }

    /// The names in a JSON file belong to each of its objects, so only a CSV file has columns that can be changed.
    public var canChangeColumns: Bool { original.kind == .csv }

    /// The columns in order.
    public var columnIDs: [ColumnID] { columnOrder ?? originalColumns }
    var originalColumns: [ColumnID] { (0 ..< original.columnCount).map(ColumnID.init(number:)) }
    func columnID(at place: Int) -> ColumnID { columnOrder?[place] ?? ColumnID(number: place) }

    /// The names of the columns in order.
    public var columns: [String] {
        let names = original.columns
        return columnOrder.map { $0.map { column in column.added.map { addedColumns[$0].name } ?? names[column.number] } } ?? names
    }

    package func columns(of table: Int) -> [String] { table == 0 ? columns : original.columns(of: table) }

    /// Whether columns were inserted, deleted or moved since the file was opened.
    package var hasOtherColumns: Bool { columnOrder != nil }

    func name(of column: ColumnID) -> String { column.added.map { addedColumns[$0].name } ?? original.columns[column.number] }

    /// The change that takes a column away.
    func changeDeletingColumn(at place: Int) throws(EditProblem) -> Change {
        guard canChangeColumns else { throw .columnsAreFixed }
        guard columnCount > 1 else { throw .lastColumn }
        var new = columnIDs
        new.remove(at: place)
        return .columns(old: columnIDs, new: new)
    }

    /// The change that moves a column, or nil if it is there already.
    func changeMovingColumn(from old: Int, to place: Int) throws(EditProblem) -> Change? {
        guard canChangeColumns else { throw .columnsAreFixed }
        guard old != place else { return nil }
        var new = columnIDs
        new.insert(new.remove(at: old), at: place)
        return .columns(old: columnIDs, new: new)
    }

    // MARK: Keeping unsaved changes

    /// Nil while the columns are those of the opened file and none was ever inserted.
    var columnRecord: ColumnRecord? {
        guard columnOrder != nil || !addedColumns.isEmpty else { return nil }
        return ColumnRecord(
            names: addedColumns.map(\.name), cells: addedColumns.map { Dictionary(uniqueKeysWithValues: $0.cells.map { ($0.key.number, $0.value) }) },
            order: columnIDs.map(\.number),
        )
    }

    /// Whether recorded columns belong to this file. The added rows have to be there already.
    func isCorrect(_ record: ColumnRecord) -> Bool {
        let columns = -record.names.count ..< original.columnCount, rows = -added.count ..< original.rowCount
        return canChangeColumns && record.cells.count == record.names.count
            && !record.order.isEmpty && Set(record.order).count == record.order.count && record.order.allSatisfy(columns.contains)
            && record.cells.allSatisfy { $0.keys.allSatisfy(rows.contains) }
    }

    // MARK: Writing them

    /// Puts the fields of each record in the order of the columns. Every field keeps its own bytes, and so does everything between the records.
    /// - Parameter file: the content with all other changes, still with the columns of the opened file.
    func rearranged(_ file: DataFile, memory: MemoryGuard) throws -> DataFile {
        guard let columnOrder, case let .csv(index) = file.content else { return file }
        let separator = try file.encoded(index.separator.rawValue)
        // In a file with one column an empty line would no longer be a record.
        let empty = try columnOrder.count == 1 ? file.encoded("\"\"") : []
        let added = try addedColumns.map { column in
            try (name: field(column.name, index, empty), cells: column.cells.mapValues { try field($0, index, empty) })
        }
        let inserted = columnOrder.compactMap(\.added).map { added[$0] }
        let newSize = inserted.reduce(0) { $0 + $1.name.count + $1.cells.values.reduce(0) { $0 + $1.count } }
        let size = file.bytes.count + newSize + index.recordCount * (inserted.count * separator.count + empty.count)
        try memory.require(size)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(size)
        var copied = 0
        for record in 0 ..< index.recordCount {
            if record & 0xFFFF == 0 { try memory.checkpoint() }
            let line = file.text
                .byteRange(index.range(record: record, column: 0).lowerBound ..< index.range(record: record, column: index.columnCount - 1).upperBound)
            bytes += file.bytes[copied ..< line.lowerBound]
            for (place, column) in columnOrder.enumerated() {
                if place > 0 { bytes += separator }
                if let number = column.added {
                    bytes += record == 0 ? added[number].name : added[number].cells[row(at: record - 1)] ?? empty
                } else {
                    let old = file.text.byteRange(index.range(record: record, column: column.number))
                    if old.isEmpty { bytes += empty } else { bytes += file.bytes[old] }
                }
            }
            copied = line.upperBound
        }
        bytes += file.bytes[copied...]

        let result = try DataFile(bytes: bytes, options: original.options, memory: memory)
        guard isExact(result, from: file, columnOrder) else { throw SaveProblem.checkFailed }
        return result
    }

    private func field(_ text: String, _ index: CSVIndex, _ empty: [UInt8]) throws(EditProblem) -> [UInt8] {
        text.isEmpty ? empty : try original.encoded(index.fieldText(for: text, wasQuoted: false))
    }

    /// Whether each field reads back: those of the file with the same bytes, and those of inserted columns with their text.
    private func isExact(_ result: DataFile, from file: DataFile, _ order: [ColumnID]) -> Bool {
        guard case let .csv(old) = file.content, case let .csv(new) = result.content,
              new.columnCount == order.count, new.recordCount == old.recordCount else { return false }
        return (0 ..< new.recordCount).allSatisfy { record in
            order.indices.allSatisfy { place in
                let range = result.text.byteRange(new.range(record: record, column: place))
                func text() -> String { result.string(ValueID(number: record * order.count + place)) }
                if let number = order[place].added {
                    let column = addedColumns[number]
                    return text().isSameText(as: record == 0 ? column.name : column.cells[row(at: record - 1)] ?? "")
                }
                let source = file.text.byteRange(old.range(record: record, column: order[place].number))
                return source.isEmpty ? text().isEmpty : result.bytes[range] == file.bytes[source]
            }
        }
    }
}
