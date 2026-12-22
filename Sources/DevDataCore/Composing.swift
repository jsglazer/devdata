/// Making the new content of a file. The original bytes are copied, and only the changed places are replaced.
extension EditedFile {
    /// Decides between places that start at the same byte.
    private enum Rank: Int { case rowsBefore, value, rowsAfter }

    private struct Place {
        let range: Range<Int>
        var rank = Rank.value
        let bytes: [UInt8]
    }

    /// The new content, read again and checked. This is the only way new file content is made.
    func composed(memory: MemoryGuard = .unlimited) throws -> DataFile {
        var places: [Place] = edits.compactMap { id, edit in
            if let row = original.csvRow(of: id), deleted.contains(RowID(original: row)) { return nil }
            return Place(range: original.text.byteRange(original.range(of: id)), bytes: edit.bytes)
        }
        if case let .csv(index) = original.content { places += try rowPlaces(index) }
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
        let addedValues = (rowCount - original.rowCount) * (canChangeRows ? columnCount : 0)
        guard result.columnCount == columnCount, result.rowCount == rowCount, result.valueCount == original.valueCount + addedValues else { return false }
        guard canChangeRows else { return edits.allSatisfy { ExactText(result.string($0.key)) == ExactText($0.value.new) } }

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
