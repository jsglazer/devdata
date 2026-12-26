/// Making the new content of a file. The original bytes are copied, and only the changed places are replaced.
extension EditedFile {
    /// Decides between places that start at the same byte.
    private enum Rank: Int { case rowsBefore, value, comma, rowsAfter }

    private struct Place {
        let range: Range<Int>
        var rank = Rank.value
        let bytes: [UInt8]
    }

    /// The new content, read again and checked. This is the only way new file content is made.
    package func composed(memory: MemoryGuard = .unlimited) throws -> DataFile {
        try rearranged(composedInOriginalColumns(memory: memory), memory: memory)
    }

    /// Values and rows, and still the columns of the opened file.
    private func composedInOriginalColumns(memory: MemoryGuard) throws -> DataFile {
        var places: [Place] = try edits.compactMap { id, edit in
            guard id.number >= 0, !isInDeletedRow(id) else { return nil }
            return try Place(range: original.text.byteRange(original.range(of: id)), bytes: original.encoded(original.fileText(id, for: edit)))
        }
        switch original.content {
        case let .csv(index): places += try rowPlaces(index)
        case let .json(index, tables): places += try rowPlaces(index, tables) + filledPlaces(index, tables)
        }
        places.sort { ($0.range.lowerBound, $0.rank.rawValue) < ($1.range.lowerBound, $1.rank.rawValue) }
        let size = places.reduce(original.bytes.count) { $0 + $1.bytes.count - $1.range.count }
        try memory.require(size)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(size)
        var copied = 0
        for place in places {
            bytes += original.bytes[copied ..< place.range.lowerBound]
            bytes += place.bytes
            copied = place.range.upperBound
        }
        bytes += original.bytes[copied...]

        let result = try DataFile(bytes: bytes, options: original.options, memory: memory)
        guard isExact(result) else { throw SaveProblem.checkFailed }
        return result
    }

    private func isInDeletedRow(_ id: ValueID) -> Bool { !deleted.isEmpty && original.row(of: id).map(deleted.contains) == true }

    /// Deleted rows of JSON lists, with their commas and comments, and added ones.
    private func rowPlaces(_ index: JSONIndex, _ tables: [JSONTable]) throws -> [Place] {
        guard !deleted.isEmpty || !added.isEmpty else { return [] }
        let text = original.text
        return try tables.enumerated().flatMap { number, table in
            let isDeleted = { (row: Int) in deleted.contains(RowID(original: row, table: number)) }
            // Rows are added to the first table only.
            let groups = number == 0 ? presentAdded : []
            let lastKept = table.rows.indices.last { !isDeleted($0) }
            let removal = JSONRowRemoval(index: index, table: table, text: text)
            let removed = removal.ranges(hasMore: groups.last.map { $0.after >= lastKept ?? -1 } ?? false, removing: isDeleted)
            var places = removed.map { Place(range: text.byteRange($0), bytes: []) }
            if !groups.isEmpty {
                let new = JSONRowAdding(removal: removal, removed: removed, lastKept: lastKept).insertions(of: groups)
                places += try new.map { insertion in
                    let bytes = try original.encoded(insertion.text)
                    return Place(range: text.byteRange(insertion.position ..< insertion.position), rank: insertion.isComma ? .comma : .rowsAfter, bytes: bytes)
                }
            }
            return places
        }
    }

    /// The added rows that are in the table now, by the row they come after.
    private var presentAdded: [JSONRowAdding.Group] {
        addedAfter.sorted { $0.key < $1.key }.compactMap { after, rows in
            let rows = rows.filter { !deleted.contains($0) }.compactMap { $0.added.map { added[$0] } }
            return rows.isEmpty ? nil : .init(after: after, rows: rows)
        }
    }

    /// Values for names that a row did not have, in the order of the columns.
    private var filled: [RowID: [(column: Int, edit: Edit)]] {
        var filled: [RowID: [(column: Int, edit: Edit)]] = [:]
        for (id, edit) in edits where id.number < 0 {
            if let place = original.missingPlace(id), !deleted.contains(place.row) { filled[place.row, default: []].append((place.column, edit)) }
        }
        return filled.mapValues { $0.sorted { $0.column < $1.column } }
    }

    /// Writes them after the row's last value, with the same spaces as before that one.
    private func filledPlaces(_ index: JSONIndex, _ tables: [JSONTable]) throws -> [Place] {
        try filled.map { row, values in
            let node = Int(tables[row.table].rows[row.number]), children = Array(index.children(node))
            let spaces = children.last.map { index.spaces(around: $0, isOnly: children.count == 1, in: original.text) } ?? (before: "", colon: ": ")
            let pairs = values.map { JSONIndex.literal(tables[row.table].columns[$0.column].name) + spaces.colon + $0.edit.jsonText }
            let new = children.isEmpty ? pairs.joined(separator: ", ") : pairs.map { "," + spaces.before + $0 }.joined()
            let position = children.last.map { index.range($0).upperBound } ?? index.range(node).lowerBound + 1
            return try Place(range: original.text.byteRange(position ..< position), bytes: original.encoded(new))
        }
    }

    /// Deleted rows with their line endings, and added rows with the line ending of the row before.
    private func rowPlaces(_ index: CSVIndex) throws -> [Place] {
        let text = original.text
        var places: [Place] = []
        for case let row? in deleted.lazy.map(\.original) {
            let start = index.range(record: row + 1, column: 0).lowerBound
            places.append(Place(range: text.byteRange(start ..< index.lineEnding(record: row + 1, in: text).upperBound), bytes: []))
        }
        for (after, rows) in addedAfter {
            let lines = rows.filter { !deleted.contains($0) }.compactMap(\.added).map { number in
                added[number].cells.map { index.fieldText(for: $0, wasQuoted: false) }.joined(separator: index.separator.rawValue)
            }
            guard !lines.isEmpty else { continue }
            let own = index.lineEnding(record: after + 1, in: text)
            let place = text.byteRange(own.upperBound ..< own.upperBound)
            if own.isEmpty {
                // The last row has no line ending, and the file stays that way. If that row is gone, the one before it has left its own.
                let first = deleted.contains(RowID(original: after)) ? "" : index.usualLineEnding(in: text)
                let new = first + lines.joined(separator: index.usualLineEnding(in: text))
                try places.append(Place(range: place, rank: .rowsAfter, bytes: original.encoded(new)))
            } else {
                let ending = text.string(own) ?? "\n"
                try places.append(Place(range: place, rank: .rowsBefore, bytes: original.encoded(lines.map { $0 + ending }.joined())))
            }
        }
        return places
    }

    /// Whether the new content has the right number of values, and each changed one reads back exactly.
    private func isExact(_ result: DataFile) -> Bool {
        if case let .json(index, tables) = original.content, case let .json(newIndex, _) = result.content { return isExact(result, index, tables, newIndex) }
        let columnCount = original.columnCount
        guard result.columnCount == columnCount, result.rowCount == rowCount, result.valueCount == (rowCount + 1) * columnCount else { return false }

        // Rows may have moved. Values of the header are in row -1 and never move.
        var columnsOfRow: [Int: [Int]] = [:]
        for id in edits.keys { if let row = original.csvRow(of: id) { columnsOfRow[row, default: []].append(id.number % columnCount) } }
        func isRight(_ row: Int, at position: Int) -> Bool {
            (columnsOfRow[row] ?? []).allSatisfy { column in
                let old = ValueID(number: (row + 1) * columnCount + column), new = ValueID(number: (position + 1) * columnCount + column)
                return ExactText(result.string(new)) == ExactText(string(old))
            }
        }
        if deleted.isEmpty, added.isEmpty { return columnsOfRow.keys.allSatisfy { isRight($0, at: $0) } }
        return isRight(-1, at: -1) && (0 ..< rowCount).allSatisfy { position in
            let row = row(at: position)
            guard let number = row.added else { return isRight(row.number, at: position) }
            return added[number].cells.indices.allSatisfy { column in
                ExactText(result.string(ValueID(number: (position + 1) * columnCount + column))) == ExactText(added[number].cells[column])
            }
        }
    }
}

private extension EditedFile {
    /// Walks through both files side by side: the same values in the same order, without the deleted rows and with the new values.
    func isExact(_ result: DataFile, _ index: JSONIndex, _ tables: [JSONTable], _ new: JSONIndex) -> Bool {
        let rowStarts = Dictionary(uniqueKeysWithValues: deleted.compactMap { row in row.original.map { (Int(tables[row.table].rows[$0]), true) } })
        // New values come where the row's own ones end.
        let filledAt = Dictionary(uniqueKeysWithValues: filled.map { row, values in
            (Int(index.nodes[Int(tables[row.table].rows[row.number])].next), values.map { (name: tables[row.table].columns[$0.column].name, edit: $0.edit) })
        })
        var position = 0
        func isRight(_ edit: Edit) -> Bool {
            let id = ValueID(number: position)
            return position < new.nodes.count && result.type(of: id) == edit.type && result.string(id).isSameText(as: edit.new)
        }
        func areFilledRight(_ node: Int) -> Bool {
            guard !filledAt.isEmpty, let values = filledAt[node] else { return true }
            return values.allSatisfy { value in
                defer { position += 1 }
                return isRight(value.edit) && new.key(position, in: result.text)?.isSameText(as: value.name) == true
            }
        }
        // Added rows come before the first row, or where the row they follow ends.
        let table = tables.first
        let addedAt = Dictionary(uniqueKeysWithValues: presentAdded.compactMap { group in
            table.map { (group.after < 0 ? Int($0.rows[0]) : Int(index.nodes[Int($0.rows[group.after])].next), group.rows) }
        })
        func areAddedRight(_ node: Int) -> Bool {
            guard !addedAt.isEmpty, let rows = addedAt[node], let table else { return true }
            return rows.allSatisfy { row in
                let cells = row.cells.indices.filter { row[$0].type != .missing }
                guard position < new.nodes.count, new.kind(position, in: result.text) == .object,
                      Int(new.nodes[position].next) == position + 1 + cells.count else { return false }
                position += 1
                return cells.allSatisfy { column in
                    defer { position += 1 }
                    return isRight(row[column]) && new.key(position, in: result.text)?.isSameText(as: table.columns[column].name) == true
                }
            }
        }
        var node = 0
        while node < index.nodes.count {
            guard areFilledRight(node), areAddedRight(node) else { return false }
            if !rowStarts.isEmpty, rowStarts[node] != nil { node = Int(index.nodes[node].next); continue }
            guard position < new.nodes.count else { return false }
            if let edit = edits.isEmpty ? nil : edits[ValueID(number: node)] {
                guard isRight(edit) else { return false }
            } else {
                let kind = index.kind(node, in: original.text)
                guard new.kind(position, in: result.text) == kind else { return false }
                if kind != .object, kind != .array, index.range(node).count != new.range(position).count { return false }
            }
            node += 1
            position += 1
        }
        return areFilledRight(node) && areAddedRight(node) && position == new.nodes.count
    }
}

extension DataFile {
    /// The comments that are deleted together with a row.
    func comments(of row: RowID) -> [String] {
        guard case let .json(index, tables) = content, let number = row.original else { return [] }
        return JSONRowRemoval(index: index, table: tables[row.table], text: text).place(number).comments.compactMap(text.string)
    }
}

extension JSONIndex {
    /// The white space before a value's name, and what is between the name and the value.
    func spaces(around node: Int, isOnly: Bool, in text: SourceText) -> (before: String, colon: String) {
        func isSpace(_ unit: UInt16) -> Bool { [ASCII.space, ASCII.tab, ASCII.lineFeed, ASCII.carriageReturn].contains(unit) }
        let key = Int(nodes[node].key), value = Int(nodes[node].start)
        var start = key
        while isSpace(text[start - 1]) { start -= 1 }
        var colon = value
        while isSpace(text[colon - 1]) { colon -= 1 }
        // A comment between the name and the value is not repeated.
        let hasColon = text[colon - 1] == ASCII.colon
        let between = hasColon ? ":" + (text.string(colon ..< value) ?? "") : ": "
        let before = text.string(start ..< key) ?? ""
        return (before.isEmpty && isOnly && between != ":" ? " " : before, between)
    }
}

private extension CSVIndex {
    /// Where the line ending of a record is. Empty for a last record without one.
    func lineEnding(record: Int, in text: SourceText) -> Range<Int> {
        let end = Int(recordEnds[record])
        guard end < text.count else { return end ..< end }
        let isPair = text[end] == ASCII.carriageReturn && end + 1 < text.count && text[end + 1] == ASCII.lineFeed
        return end ..< end + (isPair ? 2 : 1)
    }

    /// The first line ending in the file that ends a record.
    func usualLineEnding(in text: SourceText) -> String {
        let first = lineEnding(record: 0, in: text)
        return first.isEmpty ? "\n" : text.string(first) ?? "\n"
    }
}
