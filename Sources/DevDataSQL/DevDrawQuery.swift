import DevDataCore

/// A SELECT written in DevDraw's query language, which takes the cells of one column:
///
///     column [WHERE conditions joined by AND/OR] [UNIQUE] [SORT column [ASC|DESC]]
///
/// Only what both languages can say is translated; for everything else the problem names the part that prevents it. The two also compare values
/// differently in rare cases, so the result still has to be checked on the file itself. `DevDrawCopy` does that.
package struct DevDrawQuery: Equatable, Sendable {
    /// Empty if the file itself is the table.
    package let table: String
    package let text: String
    /// SQL puts missing values first here, and DevDraw always puts them last.
    package let sortsMissingFirst: Bool

    package init(_ sql: String, for file: DataFile) throws(SQLProblem) {
        var parser = try Parser(sql, file)
        self = try parser.query()
    }

    fileprivate init(table: String, text: String, sortsMissingFirst: Bool) {
        self.table = table
        self.text = text
        self.sortsMissingFirst = sortsMissingFirst
    }
}

private struct Comparison: Equatable {
    let column: String
    let sign: String
    let value: String
    var isNumber = false

    var text: String { "\(DevDrawText.name(column)) \(sign) \(isNumber ? value : DevDrawText.quoted(value))" }
}

private enum DevDrawText {
    static let keywords: Set<String> = ["WHERE", "AND", "OR", "UNIQUE", "SORT", "ASC", "DESC"]

    static func quoted(_ text: String) -> String { "\"" + text.split(separator: "\"", omittingEmptySubsequences: false).joined(separator: "\"\"") + "\"" }
    static func name(_ name: String) -> String {
        name.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil && !keywords.contains(name.uppercased()) ? name : quoted(name)
    }
}

/// Reads the statement. Conditions are kept as groups joined by OR, each with comparisons joined by AND, because DevDraw has no brackets.
private struct Parser {
    typealias Groups = [[Comparison]]
    private static let largestCount = 60
    private static let opposites = ["=": "!=", "!=": "=", "<": ">=", ">=": "<", ">": "<=", "<=": ">"]
    private static let mirrored = ["=": "=", "!=": "!=", "<": ">", ">=": "<=", ">": "<", "<=": ">="]

    private let tokens: [SQLToken]
    private var position = 0
    private let file: DataFile
    private let names: SQLNames
    private var table = 0

    init(_ sql: String, _ file: DataFile) throws(SQLProblem) {
        var tokens = try SQLToken.all(in: sql)
        while tokens.last?.text == ";" { tokens.removeLast() }
        if tokens.contains(where: { $0.kind == .sign && $0.text == ";" }) { throw SQLProblem("Only one statement can become a DevDraw query.") }
        self.tokens = tokens
        self.file = file
        names = SQLNames(file)
    }

    private static func unknown(_ part: String) -> SQLProblem { SQLProblem("DevDraw's queries have no \(part).") }

    // MARK: Words

    private var next: SQLToken? { position < tokens.count ? tokens[position] : nil }

    private func isNext(_ word: String) -> Bool { next.map { $0.kind == .word && $0.upper == word } == true }

    private mutating func accept(_ word: String) -> Bool {
        guard isNext(word) else { return false }
        position += 1
        return true
    }

    private mutating func acceptSign(_ sign: String) -> Bool {
        guard let next, next.kind == .sign, next.text == sign else { return false }
        position += 1
        return true
    }

    private static func name(_ token: SQLToken) -> String? {
        switch token.kind {
        case .word: return token.text
        case .quotedName:
            let inner = String(token.text.dropFirst().dropLast())
            return token.text.first == "`" ? inner.split(separator: "``", omittingEmptySubsequences: false).joined(separator: "`") : inner
        case .number, .string, .sign: return nil
        }
    }

    // MARK: The statement

    mutating func query() throws(SQLProblem) -> DevDrawQuery {
        guard accept("SELECT") else {
            throw SQLProblem(next == nil ? "Type a SELECT statement first." : "DevDraw only reads data. Only a SELECT can become a DevDraw query.")
        }
        let isUnique = accept("DISTINCT")
        if !isUnique { _ = accept("ALL") }
        // The names of the columns are only known after FROM.
        let start = position
        try skipToFrom()
        try readTable()
        let end = position
        position = start
        let column = try resultColumn()
        position = end

        let groups: Groups = accept("WHERE") ? try either(isNegated: false) : []
        var text = DevDrawText.name(column)
        if !groups.isEmpty { text += " WHERE " + groups.map { $0.map(\.text).joined(separator: " AND ") }.joined(separator: " OR ") }
        if isUnique { text += " UNIQUE" }
        var sortsMissingFirst = false
        if accept("ORDER") {
            guard accept("BY") else { throw SQLProblem("BY is missing after ORDER.") }
            guard next.flatMap(Self.name) != nil else { throw SQLProblem("DevDraw sorts by a column only. Name it after ORDER BY.") }
            let sort = try self.column()
            if isUnique, sort != column { throw SQLProblem("With DISTINCT, DevDraw can sort only by the same column.") }
            let isDescending = accept("DESC")
            if !isDescending { _ = accept("ASC") }
            sortsMissingFirst = !isDescending
            if accept("NULLS") {
                sortsMissingFirst = accept("FIRST")
                if !sortsMissingFirst, !accept("LAST") { throw SQLProblem("FIRST or LAST is missing after NULLS.") }
            }
            if acceptSign(",") { throw SQLProblem("DevDraw sorts by one column only.") }
            text += " SORT \(DevDrawText.name(sort))\(isDescending ? " DESC" : "")"
        }
        if let next { throw Self.unknown(next.upper) }
        return DevDrawQuery(table: file.tableName(table) ?? "", text: text, sortsMissingFirst: sortsMissingFirst)
    }

    private mutating func skipToFrom() throws(SQLProblem) {
        var depth = 0
        while let token = next, depth > 0 || !isNext("FROM") {
            if token.text == "(" { depth += 1 } else if token.text == ")" { depth -= 1 }
            position += 1
        }
        guard accept("FROM") else { throw SQLProblem("DevDraw needs one column of a table: SELECT column FROM \(names.tables.first?.name ?? "data").") }
    }

    private mutating func readTable() throws(SQLProblem) {
        guard let name = next.flatMap(Self.name) else { throw Self.unknown("SELECT inside another one") }
        guard let found = names.tables.firstIndex(where: { $0.name.lowercased() == name.lowercased() }) else {
            throw SQLProblem("“\(name)” is not a table of this file.")
        }
        table = found
        position += 1
        guard let next, next.kind != .word || !["WHERE", "ORDER", "GROUP", "LIMIT", "HAVING", "WINDOW", "UNION", "EXCEPT", "INTERSECT"].contains(next.upper)
        else { return }
        if next.text == "," || ["JOIN", "INNER", "LEFT", "RIGHT", "FULL", "CROSS", "NATURAL"].contains(next.upper) { throw Self.unknown("joins") }
        throw SQLProblem("DevDraw has no other names for tables. Remove “\(next.text)” after \(name).")
    }

    private mutating func resultColumn() throws(SQLProblem) -> String {
        if next?.text == "*" { throw SQLProblem("DevDraw takes one column. Name it instead of *.") }
        let column = try column()
        if accept("AS") { position += 1 }
        if acceptSign(",") { throw SQLProblem("DevDraw takes one column only.") }
        guard isNext("FROM") else { throw SQLProblem("DevDraw takes a column as it is, without calculations.") }
        return column
    }

    /// The name as it is in the file.
    private mutating func column() throws(SQLProblem) -> String {
        guard let token = next,
              var name = Self.name(token) else { throw SQLProblem("DevDraw needs the name of a column\(next.map { " instead of \($0.text)" } ?? "").") }
        position += 1
        if next?.text == "(" { throw Self.unknown("functions such as \(token.text)") }
        if acceptSign(".") {
            guard name.lowercased() == names.tables[table].name.lowercased(), let second = next.flatMap(Self.name) else {
                throw SQLProblem("“\(name)” is not the table of this query.")
            }
            name = second
            position += 1
        }
        guard let index = names.tables[table].columns.firstIndex(where: { $0.lowercased() == name.lowercased() }) else {
            if token.kind == .word, ["CASE", "CAST", "NOT", "EXISTS"].contains(token.upper) { throw Self.unknown(token.upper) }
            if ["rowid", "oid", "_rowid_"].contains(name.lowercased()) { throw Self.unknown("row numbers") }
            throw SQLProblem("There is no column “\(name)”.")
        }
        return file.columns(of: table)[index]
    }

    // MARK: Conditions

    private mutating func either(isNegated: Bool) throws(SQLProblem) -> Groups {
        var parts = try [both(isNegated: isNegated)]
        while accept("OR") { try parts.append(both(isNegated: isNegated)) }
        return try isNegated ? Self.and(parts) : Self.or(parts)
    }

    private mutating func both(isNegated: Bool) throws(SQLProblem) -> Groups {
        var parts = try [single(isNegated: isNegated)]
        while accept("AND") { try parts.append(single(isNegated: isNegated)) }
        return try isNegated ? Self.or(parts) : Self.and(parts)
    }

    private static func or(_ parts: [Groups]) throws(SQLProblem) -> Groups { try checked(parts.flatMap(\.self)) }

    /// `(a OR b) AND c` is `a AND c OR b AND c`.
    private static func and(_ parts: [Groups]) throws(SQLProblem) -> Groups {
        var result: Groups = [[]]
        for part in parts { result = try checked(result.flatMap { first in part.map { first + $0 } }) }
        return result
    }

    private static func checked(_ groups: Groups) throws(SQLProblem) -> Groups {
        guard groups.reduce(0, { $0 + $1.count }) <= largestCount
        else { throw SQLProblem("Without brackets, as DevDraw needs them, the conditions get too long.") }
        return groups
    }

    /// NOT is moved into the comparisons. That is exact also for missing values, which match neither a comparison nor its opposite in both languages.
    private mutating func single(isNegated: Bool) throws(SQLProblem) -> Groups {
        if accept("NOT") { return try single(isNegated: !isNegated) }
        if acceptSign("(") {
            let groups = try either(isNegated: isNegated)
            guard acceptSign(")") else { throw SQLProblem("DevDraw cannot take what is inside these brackets\(next.map { ", from “\($0.text)”" } ?? "").") }
            return groups
        }
        if let value = try literal() {
            let sign = try sign()
            return try [[comparison(column(), Self.mirrored[sign] ?? sign, value, isNegated)]]
        }
        let column = try column()
        if accept("ISNULL") { return Self.missing(column, isNegated) }
        if accept("NOTNULL") { return Self.missing(column, !isNegated) }
        if accept("IS") {
            let isNot = accept("NOT")
            guard accept("NULL") else { throw Self.unknown("IS, except IS NULL and IS NOT NULL") }
            return Self.missing(column, isNegated != isNot)
        }
        let isOpposite = accept("NOT") != isNegated
        if accept("BETWEEN") {
            let low = try value()
            guard accept("AND") else { throw SQLProblem("AND is missing after BETWEEN.") }
            let parts = try [[[comparison(column, ">=", low, isOpposite)]], [[comparison(column, "<=", value(), isOpposite)]]]
            return try isOpposite ? Self.or(parts) : Self.and(parts)
        }
        if accept("IN") {
            guard acceptSign("("), !isNext("SELECT") else { throw Self.unknown("SELECT inside another one") }
            var parts: [Groups] = []
            repeat { try parts.append([[comparison(column, "=", value(), isOpposite)]]) } while acceptSign(",")
            guard acceptSign(")") else { throw SQLProblem("DevDraw can compare only with single values in a list.") }
            return try isOpposite ? Self.and(parts) : Self.or(parts)
        }
        return try [[comparison(column, sign(), value(), isOpposite)]]
    }

    /// A blank cell and NA match nothing in DevDraw but `= ""` and `= "NA"`.
    private static func missing(_ column: String, _ isNegated: Bool) -> Groups {
        isNegated ? [[Comparison(column: column, sign: "!=", value: "NA")]]
            : [[Comparison(column: column, sign: "=", value: "NA")], [Comparison(column: column, sign: "=", value: "")]]
    }

    private func comparison(_ column: String, _ sign: String, _ value: (text: String, isNumber: Bool), _ isNegated: Bool) throws(SQLProblem) -> Comparison {
        let sign = isNegated ? Self.opposites[sign] ?? sign : sign
        if ValueRule.isMissing(value.text, naIsText: false), sign != "!=" {
            throw SQLProblem("Comparing with '\(value.text)' finds missing cells in DevDraw and nothing in SQL. Use IS NULL.")
        }
        return Comparison(column: column, sign: sign, value: value.text, isNumber: value.isNumber)
    }

    private mutating func sign() throws(SQLProblem) -> String {
        guard let next else { throw SQLProblem("A comparison is missing at the end.") }
        let signs = ["=": "=", "==": "=", "<>": "!=", "!=": "!=", "<": "<", "<=": "<=", ">": ">", ">=": ">="]
        guard next.kind == .sign, let sign = signs[next.text] else {
            throw next.kind == .word ? Self.unknown(next.upper) : SQLProblem("DevDraw compares a column as it is, without calculations.")
        }
        position += 1
        return sign
    }

    private mutating func value() throws(SQLProblem) -> (text: String, isNumber: Bool) {
        if let value = try literal() { return value }
        if let next, ["TRUE", "FALSE"].contains(next.upper), next.kind == .word {
            position += 1
            // As `PreparedSQL` reads them.
            return (file.kind == .csv ? next.text : next.text.lowercased(), false)
        }
        throw SQLProblem("DevDraw compares a column only with a number or a text in quotes\(next.map { ", not with \($0.text)" } ?? "").")
    }

    /// A number or text. Nil if something else follows.
    private mutating func literal() throws(SQLProblem) -> (text: String, isNumber: Bool)? {
        let isNegative = next?.text == "-" && position + 1 < tokens.count && tokens[position + 1].kind == .number
        if isNegative { position += 1 }
        guard let token = next, token.kind == .number || token.kind == .string else { return nil }
        position += 1
        if let next, next.kind == .sign, ["+", "-", "*", "/", "%", "||", "&", "|", "<<", ">>", "->"].contains(next.text) { throw Self.unknown("calculations") }
        if token.kind == .string {
            return (String(token.text.dropFirst().dropLast()).split(separator: "''", omittingEmptySubsequences: false).joined(separator: "'"), false)
        }
        guard token.text.wholeMatch(of: /(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?/) != nil else { throw SQLProblem("DevDraw does not know the number \(token.text).") }
        return ((isNegative ? "-" : "") + token.text, true)
    }
}
