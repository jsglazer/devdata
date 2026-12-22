public enum Separator: String, Sendable, CaseIterable {
    case comma = ","
    case semicolon = ";"

    var unit: UInt16 { self == .comma ? ASCII.comma : ASCII.semicolon }
}

/// Where each field of a CSV file is. Holds positions only, so a file of 10 million fields needs 40 MB here and no object per field.
struct CSVIndex: Sendable {
    let separator: Separator
    let columnCount: Int
    /// The first position of every field, record after record. The first record is the header.
    fileprivate(set) var fieldStarts: [UInt32] = []
    /// The position after the last field of each record.
    fileprivate(set) var recordEnds: [UInt32] = []

    var recordCount: Int { recordEnds.count }

    /// The field with its quotes, if it has any.
    func range(record: Int, column: Int) -> Range<Int> {
        let field = record * columnCount + column
        let end = column + 1 < columnCount ? Int(fieldStarts[field + 1]) - 1 : Int(recordEnds[record])
        return Int(fieldStarts[field]) ..< end
    }

    static func read(_ text: SourceText, separator: Separator?, memory: MemoryGuard) throws -> CSVIndex {
        if let separator { return try text.scan(CSVScan(text: text, separator: separator, memory: memory)) }
        // The separator is the one the header has more of. If the rows contradict that, the other one gets a chance.
        let likely = try text.scan(HeaderSeparator())
        do {
            return try text.scan(CSVScan(text: text, separator: likely, memory: memory))
        } catch let problem as OpenProblem {
            guard case .malformed = problem else { throw problem }
            let other: Separator = likely == .comma ? .semicolon : .comma
            do {
                let index = try text.scan(CSVScan(text: text, separator: other, memory: memory))
                if index.columnCount > 1 { return index }
            } catch OpenProblem.malformed {}
            throw problem
        }
    }

    /// The text inside a field: without its quotes, and with doubled quotes made single.
    static func unquoted(_ raw: String) -> String? {
        guard raw.utf8.first == UInt8(ascii: "\"") else { return raw }
        let quote = UInt8(ascii: "\"")
        var out: [UInt8] = []
        var isSecondQuote = false
        for byte in raw.utf8.dropFirst().dropLast() {
            isSecondQuote = byte == quote && !isSecondQuote
            if byte != quote || isSecondQuote { out.append(byte) }
        }
        return String(validating: out, as: UTF8.self)
    }

    /// How a new value is written. Quotes are added only when needed, and kept if the field had them.
    func fieldText(for value: String, wasQuoted: Bool) -> String {
        let needsQuotes = value.utf8.contains { $0 == UInt8(ascii: "\"") || $0 == 0x0A || $0 == 0x0D || UInt16($0) == separator.unit }
        // In a file with one column an empty line would no longer be a record.
        let wouldVanish = value.isEmpty && columnCount == 1
        guard wasQuoted || needsQuotes || wouldVanish else { return value }
        var out = String.UnicodeScalarView("\"".unicodeScalars)
        for scalar in value.unicodeScalars {
            if scalar == "\"" { out.append(scalar) }
            out.append(scalar)
        }
        out.append("\"")
        return String(out)
    }
}

private struct HeaderSeparator: TextScan {
    func run(_ units: some CodeUnits) -> Separator {
        var commas = 0, semicolons = 0, isQuoted = false
        for index in 0 ..< units.count {
            let unit = units[index]
            if unit == ASCII.quote { isQuoted.toggle() }
            if isQuoted { continue }
            if unit == ASCII.comma { commas += 1 }
            if unit == ASCII.semicolon { semicolons += 1 }
            if unit == ASCII.lineFeed || unit == ASCII.carriageReturn, index > 0 { break }
        }
        return semicolons > commas ? .semicolon : .comma
    }
}

/// Finds every field in one pass. A record that is not well formed is an error, because a shifted column would put values under the wrong heading.
private struct CSVScan: TextScan {
    let text: SourceText
    let separator: Separator
    let memory: MemoryGuard

    func run(_ units: some CodeUnits) throws -> CSVIndex {
        let separator = separator.unit
        var bound = (fields: 1, records: 1)
        for index in 0 ..< units.count {
            let unit = units[index]
            if unit == separator { bound.fields += 1 }
            if unit == ASCII.lineFeed || unit == ASCII.carriageReturn { bound.fields += 1; bound.records += 1 }
        }
        try memory.require((bound.fields + bound.records) * MemoryLayout<UInt32>.size)
        var starts: [UInt32] = [], ends: [UInt32] = []
        starts.reserveCapacity(bound.fields)
        ends.reserveCapacity(bound.records)

        var position = 0, columnCount = 0
        while position < units.count {
            let start = position
            let firstField = starts.count
            while true {
                starts.append(UInt32(position))
                position = try endOfField(units, from: position, recordStart: start)
                guard position < units.count, units[position] == separator else { break }
                position += 1
            }
            let end = position
            if position < units.count {
                let isPair = units[position] == ASCII.carriageReturn && position + 1 < units.count && units[position + 1] == ASCII.lineFeed
                position += isPair ? 2 : 1
            }
            // An empty line is not a record. It stays in the file as it is.
            if end == start { starts.removeLast(); continue }
            let fields = starts.count - firstField
            if ends.isEmpty { columnCount = fields }
            guard fields == columnCount else { throw problem(at: start, "This row has \(fields) fields, but the header has \(columnCount).") }
            ends.append(UInt32(end))
            if ends.count & 0xFFFF == 0 { try memory.checkpoint() }
        }
        guard !ends.isEmpty else { throw OpenProblem.empty }
        return CSVIndex(separator: self.separator, columnCount: columnCount, fieldStarts: starts, recordEnds: ends)
    }

    private func isEnd(_ unit: UInt16) -> Bool { unit == separator.unit || unit == ASCII.lineFeed || unit == ASCII.carriageReturn }

    @inline(__always)
    private func endOfField(_ units: some CodeUnits, from start: Int, recordStart: Int) throws -> Int {
        var position = start
        guard position < units.count, units[position] == ASCII.quote else {
            while position < units.count, !isEnd(units[position]) { position += 1 }
            return position
        }
        position += 1
        while true {
            guard position < units.count else { throw problem(at: recordStart, "A quoted field that starts in this row has no closing quote.") }
            if units[position] == ASCII.quote {
                guard position + 1 < units.count, units[position + 1] == ASCII.quote else { break }
                position += 1
            }
            position += 1
        }
        position += 1
        guard position == units.count || isEnd(units[position]) else { throw problem(at: position, "There is text after a closing quote.") }
        return position
    }

    private func problem(at position: Int, _ reason: String) -> OpenProblem { .malformed(line: text.line(at: position), reason: reason) }
}
