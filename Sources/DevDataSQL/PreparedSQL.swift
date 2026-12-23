/// A statement, checked and made ready for SQLite.
///
/// SQLite applies DevData's comparison rule only to columns. The result of `coalesce(price, 0)` or `max(price)` is text without a rule,
/// and SQLite would call every text greater than every number. So those results, and the values they are compared with, are marked here as text with the rule.
struct PreparedSQL {
    enum Verb: String { case select = "SELECT", with = "WITH", values = "VALUES", update = "UPDATE", delete = "DELETE" }

    let verb: Verb
    /// For SQLite's own error messages and the names of the result columns.
    let plain: String
    /// What is run.
    let marked: String
    /// Whether a condition compares with an empty text or NA, which match nothing because they are NULL.
    let comparesWithBlank: Bool
    let comparesWithNA: Bool

    private static let start = "CAST(", end = " AS TEXT) COLLATE \(ruleName)"
    static let ruleName = "DEVDATA"
    private static let comparisons: Set<String> = ["=", "==", "<>", "!=", "<", "<=", ">", ">="]

    /// Functions whose result is always a number that SQLite made.
    static let numberFunctions: Set<String> = [
        "abs", "acos", "acosh", "asin", "asinh", "atan", "atan2", "atanh", "avg", "ceil", "ceiling", "cos", "cosh", "count", "cume_dist", "degrees",
        "dense_rank", "exp", "floor", "glob", "instr", "julianday", "length", "like", "ln", "log", "log10", "log2", "mod", "ntile", "octet_length",
        "percent_rank", "pi", "pow", "power", "radians", "random", "rank", "round", "row_number", "sign", "sin", "sinh", "sqrt", "sum", "tan", "tanh",
        "total", "trunc", "unicode", "unixepoch",
    ]
    /// Functions whose result can be a text from the file.
    static let textFunctions: Set<String> = [
        "char", "coalesce", "concat", "concat_ws", "current_date", "current_time", "current_timestamp", "date", "datetime", "first_value", "format",
        "group_concat", "hex", "if", "ifnull", "iif", "lag", "last_value", "lead", "lower", "ltrim", "max", "min", "nth_value", "nullif", "printf",
        "replace", "rtrim", "strftime", "string_agg", "substr", "substring", "time", "timediff", "trim", "upper",
    ]

    /// - Parameter onlyReads: whether only SELECT is possible, for the messages. The authorizer is what refuses everything else.
    init(_ sql: String, isJSON: Bool, onlyReads: Bool) throws(SQLProblem) {
        var tokens = try SQLToken.all(in: sql)
        if let end = tokens.firstIndex(where: { $0.kind == .sign && $0.text == ";" }) {
            guard tokens[end...].allSatisfy({ $0.text == ";" })
            else { throw SQLProblem("Only one statement can run at a time. There is more after the first “;”.") }
            tokens.removeSubrange(end...)
        }
        guard let first = tokens.first else { throw SQLProblem(onlyReads ? "Type a SELECT statement." : "Type a SELECT, UPDATE or DELETE statement.") }
        guard first.kind == .word, let verb = Verb(rawValue: first.upper) else {
            throw SQLProblem(onlyReads ? "Only SELECT can be used here, not \(first.text)." :
                "Only SELECT, UPDATE and DELETE can be used here, not \(first.text).")
        }
        self.verb = verb
        plain = tokens.map { ($0.followsSpace ? " " : "") + $0.text }.joined()

        // TRUE and FALSE are the numbers 1 and 0 in SQLite, but words in a file.
        for index in tokens.indices.dropFirst() where Self.isComparison(tokens[index - 1]) && tokens[index].kind == .word {
            guard ["TRUE", "FALSE"].contains(tokens[index].upper) else { continue }
            tokens[index] = SQLToken(kind: .string, text: "'\(isJSON ? tokens[index].text.lowercased() : tokens[index].text)'")
        }
        let compared = Self.comparedTexts(tokens)
        comparesWithBlank = compared.contains { $0.dropFirst().dropLast().allSatisfy(\.isWhitespace) }
        comparesWithNA = compared.contains("'NA'")
        marked = Self.marked(tokens)
    }

    private static func isComparison(_ token: SQLToken) -> Bool { token.kind == .sign && comparisons.contains(token.text) }

    /// The texts in quotes that a condition compares with. The = of SET is none.
    private static func comparedTexts(_ tokens: [SQLToken]) -> [String] {
        var isCondition = false, found: [String] = []
        for (index, token) in tokens.enumerated() {
            if token.kind == .word { switch token.upper {
            case "SET", "SELECT": isCondition = false
            case "WHERE", "WHEN", "ON", "HAVING": isCondition = true
            default: break
            } }
            if isCondition, token.kind == .string, index > 0, isComparison(tokens[index - 1]) { found.append(token.text) }
        }
        return found
    }

    // MARK: Marking

    private static func marked(_ tokens: [SQLToken]) -> String {
        var before = Array(repeating: "", count: tokens.count), after = before
        func mark(_ first: Int, _ last: Int) {
            before[first] = start + before[first]
            after[last] += end
        }
        let closing = closingBrackets(tokens)
        var cases: [Int] = []
        for (index, token) in tokens.enumerated() {
            switch token.kind {
            case .word where token.upper == "CASE": cases.append(index)
            case .word where token.upper == "END": if let first = cases.popLast() { mark(first, index) }
            case .word, .quotedName:
                if textFunctions.contains(name(token)), let last = endOfCall(tokens, index, closing) { mark(index, last) }
            case .number, .string:
                let isCompared = (index > 0 && isComparison(tokens[index - 1])) || (index + 1 < tokens.count && isComparison(tokens[index + 1]))
                // Other ways to write a number, such as 0x10, are left to SQLite.
                let isPlain = token.kind == .string || token.text.unicodeScalars.allSatisfy { "0123456789.eE+-".unicodeScalars.contains($0) }
                guard isCompared, isPlain else { break }
                // Quotes keep a number as it is typed, such as 1.10.
                if token.kind == .number { before[index] = "'"; after[index] = "'" }
                mark(index, index)
            case .sign: break
            }
        }
        return tokens.indices.map { before[$0] + tokens[$0].text + after[$0] }.joined(separator: " ")
    }

    private static func name(_ token: SQLToken) -> String {
        (token.kind == .quotedName ? String(token.text.dropFirst().dropLast()) : token.text).lowercased()
    }

    private static func closingBrackets(_ tokens: [SQLToken]) -> [Int: Int] {
        var open: [Int] = [], closing: [Int: Int] = [:]
        for (index, token) in tokens.enumerated() where token.kind == .sign {
            if token.text == "(" { open.append(index) }
            if token.text == ")", let first = open.popLast() { closing[first] = index }
        }
        return closing
    }

    /// The last token of a function call with its FILTER and OVER, or nil if this name is none.
    private static func endOfCall(_ tokens: [SQLToken], _ index: Int, _ closing: [Int: Int]) -> Int? {
        func word(_ position: Int) -> String? { position < tokens.count && tokens[position].kind == .word ? tokens[position].upper : nil }
        guard index + 1 < tokens.count, tokens[index + 1].text == "(", var last = closing[index + 1] else { return nil }
        // `WITH max(a) AS (SELECT …)` names a table.
        if word(last + 1) == "AS" {
            let isTable = last + 2 < tokens.count && tokens[last + 2].text == "("
            if isTable || ["MATERIALIZED", "NOT"].contains(word(last + 2) ?? "") { return nil }
        }
        if word(last + 1) == "FILTER", let end = closing[last + 2] { last = end }
        if word(last + 1) == "OVER" { last = closing[last + 2] ?? min(last + 2, tokens.count - 1) }
        return last
    }
}
