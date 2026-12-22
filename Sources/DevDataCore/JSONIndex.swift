/// One JSON value: 16 bytes, however long its text is.
struct JSONNode: Sendable {
    static let noKey = UInt32.max

    var start: UInt32
    var end: UInt32 = 0
    /// Where the opening quote of the value's key is.
    var key: UInt32
    /// The index of the first node after this value and everything inside it.
    var next: UInt32 = 0
}

/// Where each value of a JSON or JSONC file is, in file order. Comments are not values; they stay in the file untouched.
struct JSONIndex: Sendable {
    enum Kind: Sendable { case object, array, string, number, bool, null }

    let nodes: [JSONNode]

    static func read(_ text: SourceText, allowsComments: Bool, memory: MemoryGuard) throws -> JSONIndex {
        try JSONIndex(nodes: text.scan(JSONScan(text: text, allowsComments: allowsComments, memory: memory)))
    }

    func range(_ node: Int) -> Range<Int> { Int(nodes[node].start) ..< Int(nodes[node].end) }

    func kind(_ node: Int, in text: SourceText) -> Kind {
        switch text[Int(nodes[node].start)] {
        case ASCII.openBrace: .object
        case ASCII.openBracket: .array
        case ASCII.quote: .string
        case ASCII.lowerT, ASCII.lowerF: .bool
        case ASCII.lowerN: .null
        default: .number
        }
    }

    func children(_ node: Int) -> some Sequence<Int> {
        let end = Int(nodes[node].next)
        return sequence(state: node + 1) { child in
            guard child < end else { return nil }
            defer { child = Int(nodes[child].next) }
            return child
        }
    }

    /// The key of a value inside an object.
    func key(_ node: Int, in text: SourceText) -> String? {
        let start = Int(nodes[node].key)
        guard let raw = text.string(start ..< Self.endOfString(from: start, in: text)) else { return nil }
        return Self.unescaped(raw) ?? raw
    }

    private static func endOfString(from start: Int, in text: SourceText) -> Int {
        var position = start + 1
        while text[position] != ASCII.quote { position += text[position] == ASCII.backslash ? 2 : 1 }
        return position + 1
    }

    /// Whether two keys are spelled the same in the file. Compares in place, because this runs for every key of every row.
    func isSameSpelling(_ first: UInt32, _ second: UInt32, in text: SourceText) -> Bool {
        var a = Int(first) + 1, b = Int(second) + 1
        while text[a] == text[b] {
            if text[a] == ASCII.quote { return true }
            if text[a] == ASCII.backslash {
                a += 1; b += 1
                guard text[a] == text[b] else { return false }
            }
            a += 1; b += 1
        }
        return false
    }

    /// Whether two keys are the same text, however they are spelled. Makes no text unless a key has an escape such as `\u0061`.
    func isSameName(_ first: UInt32, _ second: UInt32, in text: SourceText) -> Bool {
        if isSameSpelling(first, second, in: text) { return true }
        guard Self.hasEscape(first, in: text) || Self.hasEscape(second, in: text) else { return false }
        func name(_ start: UInt32) -> ExactText? {
            text.string(Int(start) ..< Self.endOfString(from: Int(start), in: text)).map { ExactText(Self.unescaped($0) ?? $0) }
        }
        return name(first) == name(second)
    }

    private static func hasEscape(_ key: UInt32, in text: SourceText) -> Bool {
        var position = Int(key) + 1
        while text[position] != ASCII.quote {
            if text[position] == ASCII.backslash { return true }
            position += 1
        }
        return false
    }

    /// The text a JSON string stands for. Nil if it has half of a surrogate pair, which no text can hold.
    static func unescaped(_ literal: String) -> String? {
        let inner = literal.utf8.dropFirst().dropLast()
        guard inner.contains(UInt8(ascii: "\\")) else { return String(inner) }
        var out: [UInt16] = []
        var units = String(inner)?.utf16.makeIterator()
        while let unit = units?.next() {
            guard unit == ASCII.backslash else { out.append(unit); continue }
            guard let escape = units?.next() else { return nil }
            switch escape {
            case 0x62: out.append(0x08)
            case ASCII.lowerF: out.append(0x0C)
            case ASCII.lowerN: out.append(ASCII.lineFeed)
            case 0x72: out.append(ASCII.carriageReturn)
            case ASCII.lowerT: out.append(ASCII.tab)
            case ASCII.lowerU:
                var value: UInt16 = 0
                for _ in 0 ..< 4 {
                    guard let digit = units?.next().flatMap(hexValue) else { return nil }
                    value = value << 4 | digit
                }
                out.append(value)
            default: out.append(escape)
            }
        }
        return String(validating: out, as: UTF16.self)
    }

    private static func hexValue(_ unit: UInt16) -> UInt16? {
        switch unit {
        case 0x30 ... 0x39: unit - 0x30
        case 0x41 ... 0x46: unit - 0x41 + 10
        case 0x61 ... 0x66: unit - 0x61 + 10
        default: nil
        }
    }

    /// The JSON string for a text. Escapes only what JSON requires.
    static func literal(_ text: String) -> String {
        var out = String.UnicodeScalarView("\"".unicodeScalars)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"", "\\": out.append("\\"); out.append(scalar)
            case "\n": out.append(contentsOf: "\\n".unicodeScalars)
            case "\r": out.append(contentsOf: "\\r".unicodeScalars)
            case "\t": out.append(contentsOf: "\\t".unicodeScalars)
            case "\0" ..< " ":
                let hex = String(scalar.value, radix: 16)
                out.append(contentsOf: ("\\u" + String(repeating: "0", count: 4 - hex.count) + hex).unicodeScalars)
            default: out.append(scalar)
            }
        }
        out.append("\"")
        return String(out)
    }

    /// Whether a text is one JSON number and nothing else. The text itself is what gets written; it is never converted.
    static func isNumber(_ text: String) -> Bool {
        var rest = Substring(text).utf8
        func isDigit(_ byte: UInt8) -> Bool { (UInt8(ascii: "0") ... UInt8(ascii: "9")).contains(byte) }
        func takeDigits() -> Int {
            let digits = rest.prefix(while: isDigit).count
            rest = rest.dropFirst(digits)
            return digits
        }
        if rest.first == UInt8(ascii: "-") { rest = rest.dropFirst() }
        let hasLeadingZero = rest.first == UInt8(ascii: "0")
        let whole = takeDigits()
        guard whole > 0, !(hasLeadingZero && whole > 1) else { return false }
        if rest.first == UInt8(ascii: ".") {
            rest = rest.dropFirst()
            guard takeDigits() > 0 else { return false }
        }
        if rest.first == UInt8(ascii: "e") || rest.first == UInt8(ascii: "E") {
            rest = rest.dropFirst()
            if rest.first == UInt8(ascii: "+") || rest.first == UInt8(ascii: "-") { rest = rest.dropFirst() }
            guard takeDigits() > 0 else { return false }
        }
        return rest.isEmpty
    }
}
