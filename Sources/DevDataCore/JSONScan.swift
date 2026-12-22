/// Checks a whole JSON text and notes where each value is, in one pass and without recursion, so deep nesting cannot overflow the stack.
struct JSONScan: TextScan {
    let text: SourceText
    let allowsComments: Bool
    let memory: MemoryGuard

    func run(_ units: some CodeUnits) throws -> [JSONNode] {
        // Every value is the first in its container, follows a comma, or is the outermost one.
        var bound = 1
        for index in 0 ..< units.count {
            let unit = units[index]
            if unit == ASCII.comma || unit == ASCII.openBrace || unit == ASCII.openBracket { bound += 1 }
        }
        try memory.require(bound * MemoryLayout<JSONNode>.size)
        var nodes: [JSONNode] = []
        nodes.reserveCapacity(bound)
        try JSONPass(units: units, scan: self).run(into: &nodes)
        return nodes
    }
}

private struct JSONPass<Units: CodeUnits> {
    private struct Container {
        let node: Int
        let isObject: Bool
        var closer: UInt16 { isObject ? ASCII.closeBrace : ASCII.closeBracket }
    }

    private enum Expected { case firstItem, itemAfterComma, commaOrEnd }

    let units: Units
    let scan: JSONScan
    private var position = 0
    private var open: [Container] = []

    init(units: Units, scan: JSONScan) {
        self.units = units
        self.scan = scan
    }

    private var current: UInt16? { position < units.count ? units[position] : nil }

    consuming func run(into nodes: inout [JSONNode]) throws {
        try skipSpace()
        guard position < units.count else { throw OpenProblem.empty }
        var expected = try value(key: JSONNode.noKey, into: &nodes)
        while let container = open.last {
            try skipSpace()
            guard let unit = current else {
                throw problem(at: Int(nodes[container.node].start), "This \(container.isObject ? "object" : "list") is never closed.")
            }
            if unit == container.closer {
                if expected == .itemAfterComma, !scan.allowsComments { throw problem("A comma before a closing bracket is allowed only in JSONC files.") }
                position += 1
                nodes[container.node].end = UInt32(position)
                nodes[container.node].next = UInt32(nodes.count)
                open.removeLast()
                expected = .commaOrEnd
            } else if expected == .commaOrEnd {
                guard unit == ASCII.comma else { throw problem("A comma or a closing bracket is missing here.") }
                position += 1
                expected = .itemAfterComma
            } else {
                expected = try value(key: container.isObject ? key() : JSONNode.noKey, into: &nodes)
            }
        }
        try skipSpace()
        guard position == units.count else { throw problem("There is something after the end of the JSON value.") }
    }

    private mutating func key() throws -> UInt32 {
        guard current == ASCII.quote else { throw problem("A name in double quotes is expected here.") }
        let start = UInt32(position)
        try string()
        try skipSpace()
        guard current == ASCII.colon else { throw problem("A colon is missing after the name.") }
        position += 1
        try skipSpace()
        return start
    }

    /// Reads a simple value whole, or steps into an object or list.
    private mutating func value(key: UInt32, into nodes: inout [JSONNode]) throws -> Expected {
        let start = position
        guard let unit = current else { throw problem("A value is missing at the end of the file.") }
        let node = nodes.count
        nodes.append(JSONNode(start: UInt32(start), key: key))
        if nodes.count & 0xFFFF == 0 { try scan.memory.checkpoint() }
        switch unit {
        case ASCII.openBrace, ASCII.openBracket:
            open.append(Container(node: node, isObject: unit == ASCII.openBrace))
            position += 1
            return .firstItem
        case ASCII.quote: try string()
        case ASCII.lowerT: try word("true")
        case ASCII.lowerF: try word("false")
        case ASCII.lowerN: try word("null")
        default: try number()
        }
        nodes[node].end = UInt32(position)
        nodes[node].next = UInt32(node + 1)
        return .commaOrEnd
    }

    @inline(__always)
    private mutating func string() throws {
        let start = position
        position += 1
        while true {
            guard position < units.count else { throw problem(at: start, "This text has no closing quote.") }
            let unit = units[position]
            if unit == ASCII.quote { position += 1; return }
            if unit < ASCII.space { throw problem("A line break or control character inside a text has to be written as an escape.") }
            position += unit == ASCII.backslash ? try escapeLength() : 1
        }
    }

    private func escapeLength() throws -> Int {
        guard position + 1 < units.count else { throw problem("This text has no closing quote.") }
        switch units[position + 1] {
        case ASCII.quote, ASCII.backslash, ASCII.slash, 0x62, ASCII.lowerF, ASCII.lowerN, 0x72, ASCII.lowerT:
            return 2
        case ASCII.lowerU:
            let isWhole = position + 5 < units.count && (2 ... 5).allSatisfy { ASCII.isHexDigit(units[position + $0]) }
            guard isWhole else { throw problem("\\u needs four hexadecimal digits.") }
            return 6
        default:
            throw problem("Unknown escape after a backslash.")
        }
    }

    private mutating func word(_ word: StaticString) throws {
        let length = word.utf8CodeUnitCount
        let matches = position + length <= units.count && (0 ..< length).allSatisfy { units[position + $0] == UInt16(word.utf8Start[$0]) }
        guard matches else { throw problem("This is not a JSON value.") }
        position += length
    }

    private mutating func number() throws {
        let start = position
        if current == ASCII.minus { position += 1 }
        let hasLeadingZero = current == ASCII.zero
        let whole = digits()
        guard whole > 0 else { throw problem(at: start, "This is not a JSON value.") }
        guard !(hasLeadingZero && whole > 1) else { throw problem(at: start, "A number cannot start with an extra zero.") }
        if current == ASCII.dot {
            position += 1
            guard digits() > 0 else { throw problem("Digits are missing after the decimal point.") }
        }
        if current == ASCII.lowerE || current == ASCII.upperE {
            position += 1
            if current == ASCII.plus || current == ASCII.minus { position += 1 }
            guard digits() > 0 else { throw problem("Digits are missing in the exponent.") }
        }
    }

    private mutating func digits() -> Int {
        let start = position
        while position < units.count, ASCII.isDigit(units[position]) { position += 1 }
        return position - start
    }

    /// Skips white space, and in JSONC files comments.
    @inline(__always)
    private mutating func skipSpace() throws {
        while position < units.count {
            let unit = units[position]
            if unit == ASCII.space || unit == ASCII.lineFeed || unit == ASCII.carriageReturn || unit == ASCII.tab {
                position += 1
            } else if unit == ASCII.slash {
                try comment()
            } else { return }
        }
    }

    private mutating func comment() throws {
        let start = position
        let second = position + 1 < units.count ? units[position + 1] : 0
        guard second == ASCII.slash || second == ASCII.asterisk else { throw problem("This is not a JSON value.") }
        guard scan.allowsComments else { throw problem("Comments are allowed only in JSONC files. Rename the file to .jsonc to open it.") }
        position += 2
        if second == ASCII.slash {
            while position < units.count, units[position] != ASCII.lineFeed, units[position] != ASCII.carriageReturn { position += 1 }
            return
        }
        while position + 1 < units.count {
            if units[position] == ASCII.asterisk, units[position + 1] == ASCII.slash { position += 2; return }
            position += 1
        }
        throw problem(at: start, "This comment is never closed.")
    }

    private func problem(_ reason: String) -> OpenProblem { problem(at: position, reason) }
    private func problem(at position: Int, _ reason: String) -> OpenProblem { .malformed(line: scan.text.line(at: position), reason: reason) }
}
