/// What belongs to one row of a JSON list: its comments, the comma after it, and its lines.
/// A comment belongs to the row if it is on the same line, or directly above without a blank line between.
struct JSONRowPlace {
    /// Where the row starts, with its comments.
    fileprivate(set) var start: Int
    /// Where the row ends, with its comments and its comma.
    fileprivate(set) var end: Int
    /// Nil for a last row without one.
    fileprivate(set) var comma: Int?
    fileprivate(set) var comments: [Range<Int>] = []
    /// The start of the first line, if nothing else is on it before the row.
    fileprivate(set) var lineStart: Int?
    /// The position after the line break, if nothing else is on the line after the row.
    fileprivate(set) var lineEnd: Int?
}

/// Finds what has to go when rows of one JSON list are deleted, so that the rest is still valid and every other comment stays.
struct JSONRowRemoval {
    private enum Piece { case space, lineBreak, comment, comma }

    let index: JSONIndex
    let table: JSONTable
    let text: SourceText

    /// Places without overlap, in order.
    /// - Parameter hasMore: whether new rows come after the last row that stays, which then still needs its comma.
    func ranges(hasMore: Bool = false, removing isDeleted: (Int) -> Bool) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var lastKept: Int?
        for row in table.rows.indices {
            guard isDeleted(row) else { lastKept = row; continue }
            ranges.append(range(row))
            // A comma on a later line goes by itself, so that a comment before it stays.
            if let comma = place(row).comma { ranges.append(comma ..< comma + 1) }
        }
        // A list must not get a comma at its end that was not there before.
        let last = table.rows.count - 1
        if !hasMore, let lastKept, lastKept < last, place(last).comma == nil, let comma = place(lastKept).comma {
            var end = comma + 1
            while text[end] == ASCII.space || text[end] == ASCII.tab { end += 1 }
            // The spaces go too if they were there only for the next row.
            ranges.append(comma ..< (end == place(lastKept + 1).start ? end : comma + 1))
        }
        ranges.sort { $0.lowerBound < $1.lowerBound }
        return ranges.reduce(into: []) { merged, range in
            if let before = merged.last, before.upperBound >= range.lowerBound {
                merged[merged.count - 1] = before.lowerBound ..< max(before.upperBound, range.upperBound)
            } else { merged.append(range) }
        }
    }

    private func range(_ row: Int) -> Range<Int> {
        let place = place(row)
        if let start = place.lineStart, let end = place.lineEnd { return start ..< end }
        if place.lineEnd == nil, row + 1 < table.rows.count {
            // The next row takes this one's place on the line.
            return place.start ..< max(place.end, self.place(row + 1).start)
        }
        // A line break before the row stays, because it can be the end of a comment.
        return (place.lineStart == nil ? skipSpacesBack(from: place.start) : place.start) ..< place.end
    }

    private func value(_ row: Int) -> Range<Int> { index.range(Int(table.rows[row])) }

    func place(_ row: Int) -> JSONRowPlace {
        let value = value(row)
        var place = JSONRowPlace(start: value.lowerBound, end: value.upperBound)
        readBefore(row, into: &place)
        readAfter(row, into: &place)
        return place
    }

    private func readBefore(_ row: Int, into place: inout JSONRowPlace) {
        let first = row > 0 ? value(row - 1).upperBound : index.range(Int(table.list)).lowerBound + 1
        let pieces = pieces(first ..< place.start)
        var next = pieces.count - 1
        // Comments before the row on its own line.
        while next >= 0, pieces[next].piece == .space || pieces[next].piece == .comment {
            if pieces[next].piece == .comment { place.start = pieces[next].range.lowerBound; place.comments.insert(pieces[next].range, at: 0) }
            next -= 1
        }
        guard next >= 0, pieces[next].piece == .lineBreak else { return }
        place.lineStart = pieces[next].range.upperBound
        // Lines above that hold comments only, up to a blank line.
        while true {
            var line: [Range<Int>] = [], position = next - 1
            while position >= 0, pieces[position].piece == .space || pieces[position].piece == .comment {
                if pieces[position].piece == .comment { line.insert(pieces[position].range, at: 0) }
                position -= 1
            }
            guard position >= 0, pieces[position].piece == .lineBreak, let start = line.first?.lowerBound else { return }
            place.comments.insert(contentsOf: line, at: 0)
            place.start = start
            place.lineStart = pieces[position].range.upperBound
            next = position
        }
    }

    private func readAfter(_ row: Int, into place: inout JSONRowPlace) {
        let isLast = row + 1 == table.rows.count
        let limit = isLast ? index.range(Int(table.list)).upperBound - 1 : value(row + 1).lowerBound
        var isSameLine = true, waiting: [Range<Int>] = []
        for (piece, range) in pieces(place.end ..< limit) {
            switch piece {
            case .space: break
            case .comment: if isSameLine { waiting.append(range) }
            case .comma:
                place.comma = range.lowerBound
                if isSameLine { place.end = range.upperBound; place.comments += waiting; waiting = [] }
            case .lineBreak:
                if isSameLine { place.lineEnd = range.upperBound; isSameLine = false }
            }
            if !isSameLine, isLast || place.comma != nil { break }
        }
        // A comment between two rows on one line belongs to the second.
        if place.lineEnd != nil || isLast {
            place.comments += waiting
            place.end = max(place.end, waiting.last?.upperBound ?? 0)
        }
    }

    private func skipSpacesBack(from position: Int) -> Int {
        var start = position
        while text[start - 1] == ASCII.space || text[start - 1] == ASCII.tab { start -= 1 }
        return start
    }

    /// What is between two values. The file was checked when it was opened, so there is nothing else.
    private func pieces(_ range: Range<Int>) -> [(piece: Piece, range: Range<Int>)] {
        var pieces: [(piece: Piece, range: Range<Int>)] = []
        var position = range.lowerBound
        while position < range.upperBound {
            let start = position, unit = text[position]
            let piece: Piece
            position += 1
            switch unit {
            case ASCII.comma: piece = .comma
            case ASCII.carriageReturn, ASCII.lineFeed:
                piece = .lineBreak
                if unit == ASCII.carriageReturn, position < range.upperBound, text[position] == ASCII.lineFeed { position += 1 }
            case ASCII.slash:
                piece = .comment
                position = endOfComment(from: start, limit: range.upperBound)
            default: piece = .space
            }
            pieces.append((piece, start ..< position))
        }
        return pieces
    }

    private func endOfComment(from start: Int, limit: Int) -> Int {
        var position = start + 2
        if text[start + 1] == ASCII.slash {
            while position < limit, text[position] != ASCII.lineFeed, text[position] != ASCII.carriageReturn { position += 1 }
            return position
        }
        while !(text[position] == ASCII.asterisk && text[position + 1] == ASCII.slash) { position += 1 }
        return position + 2
    }
}
