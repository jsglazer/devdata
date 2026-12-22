/// Finds where new rows of a JSON list go and how they are written, so that they look like the rows around them.
/// Commas are only added or left out where the new order needs it, and no comment moves to another row.
struct JSONRowAdding {
    /// New rows in order, and the row of the opened file they come after, or -1.
    struct Group {
        let after: Int
        let rows: [EditedFile.AddedRow]
    }

    struct Insertion {
        let position: Int
        let text: String
        var isComma = false
    }

    /// Where new rows go: rows between which everything was deleted go to the same place.
    private struct Place {
        let position: Int
        /// Where the text ends that stays in front of them.
        let before: Int
        /// The row of the opened file that they look like.
        let model: Int
        var rows: [EditedFile.AddedRow]
    }

    let removal: JSONRowRemoval
    /// What goes because of deleted rows, in order.
    let removed: [Range<Int>]
    /// The last row of the opened file that stays.
    let lastKept: Int?

    private var text: SourceText { removal.text }
    private var table: JSONTable { removal.table }
    private var index: JSONIndex { removal.index }

    /// - Parameter groups: in the order of the rows.
    func insertions(of groups: [Group]) -> [Insertion] {
        let last = table.rows.count - 1, hasCommaAtEnd = removal.place(last).comma != nil
        var insertions: [Insertion] = []
        if groups.last?.after == last, lastKept == last, !hasCommaAtEnd {
            // A comment behind the row stays with it only if the comma of a row on the same line comes after both.
            let place = removal.place(last)
            insertions.append(Insertion(position: place.lineEnd == nil ? place.end : value(last).upperBound, text: ",", isComma: true))
        }
        var places: [Place] = []
        for group in groups {
            let place = place(after: group.after)
            if places.last?.position == place.position { places[places.count - 1].rows += group.rows } else {
                places.append(Place(position: place.position, before: place.before, model: max(0, group.after), rows: group.rows))
            }
        }
        let isAtEnd = (groups.last?.after ?? -1) >= lastKept ?? -1
        for (number, place) in places.enumerated() {
            let style = Style(object: place.model, of: self)
            let isLast = isAtEnd && number == places.count - 1 && !hasCommaAtEnd
            let rows = place.rows.enumerated().map { $1.text(table, style) + (isLast && $0 == place.rows.count - 1 ? "" : ",") }
            insertions.append(Insertion(position: place.position, text: joined(rows, at: place.position, before: place.before, model: place.model, style)))
        }
        return insertions
    }

    /// Where rows after another one go, and where the text ends that stays in front of them.
    private func place(after row: Int) -> (position: Int, before: Int) {
        let position: Int
        if row < 0 {
            let first = removal.place(0)
            position = first.lineStart ?? first.start
        } else {
            let place = removal.place(row)
            let afterComma = place.comma.map { $0 + 1 } ?? 0
            // Below the row's line, unless its comma is further down.
            position = place.lineEnd.flatMap { $0 >= afterComma ? $0 : nil } ?? max(place.end, afterComma)
        }
        // Inside or beside something that goes, the new rows come after it.
        var low = 0, high = removed.count
        while low < high {
            let middle = (low + high) / 2
            if removed[middle].upperBound < position { low = middle + 1 } else { high = middle }
        }
        guard low < removed.count, removed[low].lowerBound <= position else { return (position, position) }
        return (removed[low].upperBound, removed[low].lowerBound)
    }

    /// New rows get lines of their own if they start at one. Otherwise they are separated like the other rows.
    private func joined(_ rows: [String], at position: Int, before: Int, model: Int, _ style: Style) -> String {
        if Self.isLineBreak(text[before - 1]) {
            let isPair = text[before - 1] == ASCII.lineFeed && text[before - 2] == ASCII.carriageReturn
            let ending = text.string(before - (isPair ? 2 : 1) ..< before) ?? "\n"
            let candidates = [model, model + 1, table.rows.count - 1].filter(table.rows.indices.contains)
            let indent = candidates.lazy.compactMap(indent).first ?? ""
            return rows.map { indent + $0 + ending }.joined()
        }
        let last = table.rows.count - 1
        let space = last > 0 ? text.spaces(before: value(last).lowerBound) : style.isCompact ? "" : " "
        let previous = text[before - 1], next = text[position]
        let start = Self.isSpace(previous) || previous == ASCII.openBracket ? "" : space
        let end = Self.isSpace(next) || next == ASCII.closeBracket ? "" : space
        return start + rows.joined(separator: space) + end
    }

    /// The white space before a row that is the first on its line.
    private func indent(_ row: Int) -> String? {
        let start = value(row).lowerBound
        var position = start
        while text[position - 1] == ASCII.space || text[position - 1] == ASCII.tab { position -= 1 }
        return Self.isLineBreak(text[position - 1]) ? text.string(position ..< start) : nil
    }

    private func value(_ row: Int) -> Range<Int> { index.range(Int(table.rows[row])) }

    private static func isLineBreak(_ unit: UInt16) -> Bool { unit == ASCII.lineFeed || unit == ASCII.carriageReturn }
    private static func isSpace(_ unit: UInt16) -> Bool { unit == ASCII.space || unit == ASCII.tab || isLineBreak(unit) }

    /// The white space inside an object of the file.
    struct Style {
        var first = "", next = " ", colon = ": ", end = ""
        /// Written without any spaces.
        var isCompact: Bool { colon == ":" }

        init(object row: Int, of adding: JSONRowAdding) {
            let index = adding.index, text = adding.text
            let hasValues = { (row: Int) in index.nodes[Int(adding.table.rows[row])].next > adding.table.rows[row] + 1 }
            guard let model = hasValues(row) ? row : adding.table.rows.indices.first(where: hasValues) else { return }
            let node = Int(adding.table.rows[model]), values = Array(index.children(node).prefix(2))
            let start = index.spaces(around: values[0], isOnly: false, in: text)
            (first, colon) = (start.before, start.colon)
            next = values.count > 1 ? index.spaces(around: values[1], isOnly: false, in: text).before
                : first.unicodeScalars.contains { $0 == "\n" || $0 == "\r" } ? first : isCompact ? "" : " "
            end = text.spaces(before: index.range(node).upperBound - 1)
        }
    }
}

private extension EditedFile.AddedRow {
    func text(_ table: JSONTable, _ style: JSONRowAdding.Style) -> String {
        let values = cells.indices.filter { self[$0].type != .missing }.map { JSONIndex.literal(table.columns[$0].name) + style.colon + self[$0].jsonText }
        return values.isEmpty ? "{}" : "{" + style.first + values.joined(separator: "," + style.next) + style.end + "}"
    }
}

private extension SourceText {
    /// The white space that ends at a position.
    func spaces(before end: Int) -> String {
        var start = end
        while start > 0, [ASCII.space, ASCII.tab, ASCII.lineFeed, ASCII.carriageReturn].contains(self[start - 1]) { start -= 1 }
        return string(start ..< end) ?? ""
    }
}
