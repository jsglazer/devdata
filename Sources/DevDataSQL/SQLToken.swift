/// One word, number, text or sign of a statement.
struct SQLToken {
    enum Kind { case word, number, string, quotedName, sign }

    let kind: Kind
    var text: String
    /// Whether white space or a comment comes before it.
    var followsSpace = true
    var upper: String { text.uppercased() }

    /// The parts of a statement without its comments.
    static func all(in sql: String) throws(SQLProblem) -> [SQLToken] {
        var scanner = Scanner(text: Array(sql.unicodeScalars)), tokens: [SQLToken] = []
        while let token = try scanner.next() { tokens.append(token) }
        return tokens
    }
}

private struct Scanner {
    let text: [Unicode.Scalar]
    private var position = 0

    init(text: [Unicode.Scalar]) { self.text = text }

    private func at(_ index: Int) -> Unicode.Scalar { index < text.count ? text[index] : "\0" }
    private func string(from start: Int) -> String { String(String.UnicodeScalarView(text[start ..< position])) }

    private static func isDigit(_ scalar: Unicode.Scalar) -> Bool { ("0" ... "9").contains(scalar) }
    private static func isWord(_ scalar: Unicode.Scalar) -> Bool {
        isDigit(scalar) || ("a" ... "z").contains(scalar) || ("A" ... "Z").contains(scalar) || scalar == "_" || scalar == "$" || scalar.value > 0x7F
    }

    mutating func next() throws(SQLProblem) -> SQLToken? {
        let before = position
        try skipSpace()
        guard position < text.count else { return nil }
        let followsSpace = position > before, start = position, scalar = text[position]
        let kind: SQLToken.Kind
        switch scalar {
        case "'", "\"", "`", "[":
            try skipQuoted()
            kind = scalar == "'" ? .string : .quotedName
        case "?", ":", "@", "#":
            throw SQLProblem("“\(scalar)” has no meaning here. Put text in single quotes.")
        case "‘", "’", "“", "”":
            throw SQLProblem("Use straight quotes: 'text' for a text and \"name\" for a column.")
        case _ where Self.isDigit(scalar) || (scalar == "." && Self.isDigit(at(position + 1))):
            skipNumber()
            kind = .number
        case _ where Self.isWord(scalar):
            while Self.isWord(at(position)) { position += 1 }
            kind = .word
        default:
            position = min(position + 2, text.count)
            if !["==", "<>", "!=", "<=", ">=", "||", "<<", ">>", "->"].contains(string(from: start)) { position = start + 1 }
            kind = .sign
        }
        let raw = string(from: start)
        return SQLToken(kind: kind, text: scalar == "\"" ? Self.name(raw) : raw, followsSpace: followsSpace)
    }

    private mutating func skipSpace() throws(SQLProblem) {
        while position < text.count {
            switch (text[position], at(position + 1)) {
            case (" ", _), ("\t", _), ("\n", _), ("\r", _), ("\u{0C}", _), ("\u{A0}", _): position += 1
            case ("-", "-"): while position < text.count, text[position] != "\n" { position += 1 }
            case ("/", "*"):
                position += 2
                while position < text.count, !(text[position] == "*" && at(position + 1) == "/") { position += 1 }
                guard position < text.count else { throw SQLProblem("A comment that starts with /* is never closed.") }
                position += 2
            default: return
            }
        }
    }

    private mutating func skipNumber() {
        let isHex = at(position) == "0" && (at(position + 1) == "x" || at(position + 1) == "X")
        while true {
            let isExponentSign = !isHex && (at(position) == "+" || at(position) == "-") && (at(position - 1) == "e" || at(position - 1) == "E")
            guard Self.isWord(at(position)) || at(position) == "." || isExponentSign else { return }
            position += 1
        }
    }

    private mutating func skipQuoted() throws(SQLProblem) {
        let open = text[position], close: Unicode.Scalar = open == "[" ? "]" : open
        position += 1
        while position < text.count {
            position += 1
            guard text[position - 1] == close else { continue }
            // Two quotes stand for one. Square brackets have no such rule.
            guard close != "]", at(position) == close else { return }
            position += 1
        }
        throw SQLProblem("The quote \(open) is never closed.")
    }

    /// A name in double quotes, written with backticks. SQLite takes `"Sttae"` for a text if there is no such column, and a typing error would go unnoticed.
    private static func name(_ quoted: String) -> String {
        var out = "`", isSecondQuote = false
        for scalar in quoted.unicodeScalars.dropFirst().dropLast() {
            isSecondQuote = scalar == "\"" && !isSecondQuote
            if isSecondQuote { continue }
            out += scalar == "`" ? "``" : String(scalar)
        }
        return out + "`"
    }
}
