/// Cells as text for the clipboard: one line for each row, with tabs between the cells, as spreadsheets write it.
public enum CellText {
    private static let tab = UInt8(ascii: "\t"), lineFeed = UInt8(ascii: "\n"), carriageReturn = UInt8(ascii: "\r"), quote = UInt8(ascii: "\"")

    /// For other programs. A cell gets quotes only where its text would be read as something else. A single cell is its plain text.
    public static func plain(_ rows: [RowID], columns: Range<Int>, of file: EditedFile) -> String {
        if rows.count == 1, columns.count == 1 { return file.text(rows[0], column: columns.lowerBound) ?? "" }
        return joined(rows, columns) { row, column in
            let text = file.text(row, column: column) ?? ""
            let needsQuotes = text.utf8.first == quote || text.utf8.contains { $0 == tab || $0 == lineFeed || $0 == carriageReturn }
            return needsQuotes ? quoted(text) : text
        }
    }

    /// For DevData itself: every text has quotes, so that a cell without any is one that holds nothing, such as a JSON null.
    public static func exact(_ rows: [RowID], columns: Range<Int>, of file: EditedFile) -> String {
        joined(rows, columns) { row, column in file.textOrNull(row, column: column).map(quoted) ?? "" }
    }

    private static func joined(_ rows: [RowID], _ columns: Range<Int>, _ text: (RowID, Int) -> String) -> String {
        var result = ""
        for (index, row) in rows.enumerated() {
            if index > 0 { result += "\n" }
            for column in columns {
                if column > columns.lowerBound { result += "\t" }
                result += text(row, column)
            }
        }
        return result
    }

    /// Works on bytes, because a quote and an accent after it are one character.
    private static func quoted(_ text: String) -> String {
        guard text.utf8.contains(quote) else { return "\"\(text)\"" }
        var bytes = [quote]
        for byte in text.utf8 { bytes.append(byte); if byte == quote { bytes.append(quote) } }
        return String(validating: bytes + [quote], as: UTF8.self) ?? ""
    }

    /// Reads cells. Rows can have different lengths.
    /// - Parameter isExact: the text is from `exact`. Then nil is a cell that holds nothing, and a line break at the end begins one more row.
    public static func cells(in text: String, isExact: Bool) -> [[String?]] {
        let bytes = Array(text.utf8)
        var rows: [[String?]] = [], row: [String?] = [], position = 0
        while true {
            if let (value, end) = quotedCell(in: bytes, at: position) {
                row.append(value)
                position = end
            } else {
                let end = bytes[position...].firstIndex { $0 == tab || $0 == lineFeed || $0 == carriageReturn } ?? bytes.count
                row.append(isExact && end == position ? nil : (String(validating: bytes[position ..< end], as: UTF8.self) ?? ""))
                position = end
            }
            if position < bytes.count, bytes[position] == tab { position += 1; continue }
            rows.append(row)
            row = []
            guard position < bytes.count else { return rows }
            position += bytes[position] == carriageReturn && position + 1 < bytes.count && bytes[position + 1] == lineFeed ? 2 : 1
            // Spreadsheets end the last line as well.
            if position == bytes.count, !isExact { return rows }
        }
    }

    /// Quotes count only around a whole cell. Any others are part of the text.
    private static func quotedCell(in bytes: [UInt8], at start: Int) -> (value: String, end: Int)? {
        guard start < bytes.count, bytes[start] == quote else { return nil }
        var value: [UInt8] = [], position = start + 1
        while position < bytes.count {
            if bytes[position] != quote { value.append(bytes[position]); position += 1; continue }
            position += 1
            guard position < bytes.count else { return (String(validating: value, as: UTF8.self) ?? "", position) }
            switch bytes[position] {
            case quote: value.append(quote); position += 1
            case tab, lineFeed, carriageReturn: return (String(validating: value, as: UTF8.self) ?? "", position)
            default: return nil
            }
        }
        return nil
    }
}
