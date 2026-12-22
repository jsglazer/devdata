/// Read access to the structure of a text, one code unit at a time. Everything CSV and JSON use as punctuation is ASCII, so it looks the same in each encoding.
protocol CodeUnits {
    var count: Int { get }
    subscript(_: Int) -> UInt16 { get }
}

private struct ByteUnits: CodeUnits {
    let base: UnsafeRawBufferPointer
    var count: Int { base.count }
    subscript(index: Int) -> UInt16 { UInt16(base[index]) }
}

private struct LittleEndianUnits: CodeUnits {
    let base: UnsafeRawBufferPointer
    var count: Int { base.count / 2 }
    subscript(index: Int) -> UInt16 { UInt16(base[index * 2]) | UInt16(base[index * 2 + 1]) << 8 }
}

private struct BigEndianUnits: CodeUnits {
    let base: UnsafeRawBufferPointer
    var count: Int { base.count / 2 }
    subscript(index: Int) -> UInt16 { UInt16(base[index * 2 + 1]) | UInt16(base[index * 2]) << 8 }
}

/// A loop over a whole text, compiled separately for each kind of code unit.
protocol TextScan {
    associatedtype Output
    func run(_ units: some CodeUnits) throws -> Output
}

/// The original bytes of a file. They never change. Positions are counted in code units after the byte order mark.
struct SourceText: Sendable {
    let bytes: [UInt8]
    let encoding: TextEncoding
    private let markLength: Int

    /// Fails if any byte has no exact meaning in the encoding.
    init(bytes: [UInt8], encoding: TextEncoding) throws {
        self.bytes = bytes
        self.encoding = encoding
        let mark = encoding.byteOrderMark
        markLength = !mark.isEmpty && bytes.starts(with: mark) ? mark.count : 0
        if let invalid = encoding.firstInvalidByte(in: bytes) {
            let line = try scan(LineCount(end: max(0, invalid - markLength) / encoding.width))
            throw OpenProblem.malformed(line: line, reason: "The text is not valid \(encoding.rawValue).")
        }
    }

    var hasByteOrderMark: Bool { markLength > 0 }
    var count: Int { (bytes.count - markLength) / encoding.width }

    func scan<Scan: TextScan>(_ scan: Scan) throws -> Scan.Output {
        try bytes.withUnsafeBytes { raw in
            let body = UnsafeRawBufferPointer(rebasing: raw[markLength...])
            return switch encoding {
            case .utf8, .latin1, .windows1252: try scan.run(ByteUnits(base: body))
            case .utf16LittleEndian: try scan.run(LittleEndianUnits(base: body))
            case .utf16BigEndian: try scan.run(BigEndianUnits(base: body))
            }
        }
    }

    subscript(position: Int) -> UInt16 {
        let start = markLength + position * encoding.width
        return switch encoding {
        case .utf8, .latin1, .windows1252: UInt16(bytes[start])
        case .utf16LittleEndian: UInt16(bytes[start]) | UInt16(bytes[start + 1]) << 8
        case .utf16BigEndian: UInt16(bytes[start + 1]) | UInt16(bytes[start]) << 8
        }
    }

    func byteRange(_ range: Range<Int>) -> Range<Int> {
        markLength + range.lowerBound * encoding.width ..< markLength + range.upperBound * encoding.width
    }

    /// The exact text of a range, or nil if the range cuts a character in two.
    func string(_ range: Range<Int>) -> String? { encoding.decode(bytes[byteRange(range)]) }

    /// The start of a range, for display. Ends at a whole character.
    func prefix(_ range: Range<Int>, limit: Int) -> String {
        guard range.count > limit else { return string(range) ?? "" }
        for cut in 0 ..< 4 { if let text = string(range.lowerBound ..< range.lowerBound + limit - cut) { return text } }
        return ""
    }

    func line(at position: Int) -> Int { (try? scan(LineCount(end: position))) ?? 1 }
}

private struct LineCount: TextScan {
    let end: Int

    func run(_ units: some CodeUnits) -> Int {
        var line = 1
        for index in 0 ..< min(end, units.count) {
            let isLineFeed = units[index] == ASCII.lineFeed
            let isLoneReturn = units[index] == ASCII.carriageReturn && !(index + 1 < units.count && units[index + 1] == ASCII.lineFeed)
            if isLineFeed || isLoneReturn { line += 1 }
        }
        return line
    }
}

enum ASCII {
    static let tab: UInt16 = 0x09, lineFeed: UInt16 = 0x0A, carriageReturn: UInt16 = 0x0D, space: UInt16 = 0x20
    static let quote: UInt16 = 0x22, asterisk: UInt16 = 0x2A, plus: UInt16 = 0x2B, comma: UInt16 = 0x2C, minus: UInt16 = 0x2D, dot: UInt16 = 0x2E
    static let slash: UInt16 = 0x2F, zero: UInt16 = 0x30, nine: UInt16 = 0x39, colon: UInt16 = 0x3A, semicolon: UInt16 = 0x3B, backslash: UInt16 = 0x5C
    static let openBracket: UInt16 = 0x5B, closeBracket: UInt16 = 0x5D, openBrace: UInt16 = 0x7B, closeBrace: UInt16 = 0x7D
    static let lowerE: UInt16 = 0x65, upperE: UInt16 = 0x45, lowerF: UInt16 = 0x66, lowerN: UInt16 = 0x6E, lowerT: UInt16 = 0x74, lowerU: UInt16 = 0x75

    static func isDigit(_ unit: UInt16) -> Bool { unit >= zero && unit <= nine }
    static func isHexDigit(_ unit: UInt16) -> Bool { isDigit(unit) || (0x41 ... 0x46).contains(unit) || (0x61 ... 0x66).contains(unit) }
}
