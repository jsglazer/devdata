/// A number held as text, such as `10`, `0.50`, `007`, ` .5 ` or `1e-5`. Compared digit by digit, so no digit of a long number is lost.
/// The same texts count as numbers as in DevDraw.
struct DecimalText {
    private let text: UnsafeRawBufferPointer
    private let isNegative: Bool
    /// The digits without leading and trailing zeros. The decimal point can be among them.
    private var digits: Range<Int>
    /// How many digits are before the decimal point. Below zero if zeros follow the point.
    private var wholeDigits: Int
    private let isZero: Bool

    init?(_ text: UnsafeRawBufferPointer) {
        self.text = text
        var position = 0, end = text.count
        while position < end, Self.isSpace(text[position]) { position += 1 }
        while end > position, Self.isSpace(text[end - 1]) { end -= 1 }
        guard position < end else { return nil }
        isNegative = text[position] == UInt8(ascii: "-")
        if isNegative || text[position] == UInt8(ascii: "+") { position += 1 }
        let wholeStart = position
        while position < end, Self.isDigit(text[position]) { position += 1 }
        let point = position
        var count = position - wholeStart
        if position < end, text[position] == UInt8(ascii: ".") {
            position += 1
            while position < end, Self.isDigit(text[position]) { position += 1; count += 1 }
        }
        guard count > 0 else { return nil }
        digits = wholeStart ..< position
        wholeDigits = point - wholeStart
        if position < end, text[position] == UInt8(ascii: "e") || text[position] == UInt8(ascii: "E") {
            guard let exponent = Self.exponent(text, position + 1 ..< end) else { return nil }
            wholeDigits += exponent
            position = end
        }
        guard position == end else { return nil }
        // Leading zeros count only for the place of the point, trailing ones for nothing.
        while let first = digits.first, !Self.isSignificant(text[first]) {
            if text[first] != UInt8(ascii: ".") { wholeDigits -= 1 }
            digits.removeFirst()
        }
        while let last = digits.last, !Self.isSignificant(text[last]) { digits.removeLast() }
        isZero = digits.isEmpty
    }

    /// Nil if it is no exponent. A huge one is cut off, which still puts the number in its place.
    private static func exponent(_ text: UnsafeRawBufferPointer, _ range: Range<Int>) -> Int? {
        var rest = range
        guard let first = rest.first else { return nil }
        let isNegative = text[first] == UInt8(ascii: "-")
        if isNegative || text[first] == UInt8(ascii: "+") { rest.removeFirst() }
        guard !rest.isEmpty else { return nil }
        var value = 0
        for position in rest {
            guard isDigit(text[position]) else { return nil }
            value = min(value * 10 + Int(text[position] - UInt8(ascii: "0")), 1 << 40)
        }
        return isNegative ? -value : value
    }

    private static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || (0x09 ... 0x0D).contains(byte) }
    private static func isDigit(_ byte: UInt8) -> Bool { (UInt8(ascii: "0") ... UInt8(ascii: "9")).contains(byte) }
    private static func isSignificant(_ byte: UInt8) -> Bool { byte != UInt8(ascii: "0") && byte != UInt8(ascii: ".") }

    private func nextDigit(_ position: inout Int) -> UInt8? {
        if position < digits.upperBound, text[position] == UInt8(ascii: ".") { position += 1 }
        guard position < digits.upperBound else { return nil }
        defer { position += 1 }
        return text[position]
    }

    /// Below zero, zero or above zero.
    func compare(_ other: DecimalText) -> Int {
        let sign = isZero ? 0 : isNegative ? -1 : 1, otherSign = other.isZero ? 0 : other.isNegative ? -1 : 1
        guard sign == otherSign, sign != 0 else { return sign - otherSign }
        guard wholeDigits == other.wholeDigits else { return wholeDigits < other.wholeDigits ? -sign : sign }
        var mine = digits.lowerBound, theirs = other.digits.lowerBound
        while true {
            switch (nextDigit(&mine), other.nextDigit(&theirs)) {
            case (nil, nil): return 0
            case (nil, _): return -sign
            case (_, nil): return sign
            case let (one?, two?): if one != two { return one < two ? -sign : sign }
            }
        }
    }

    /// The same bytes for equal numbers.
    var key: [UInt8] {
        guard !isZero else { return [UInt8(ascii: "0")] }
        var key = isNegative ? [UInt8(ascii: "-")] : [], position = digits.lowerBound
        while let digit = nextDigit(&position) { key.append(digit) }
        return key + Array("e\(wholeDigits)".utf8)
    }
}

/// The one rule for comparing values in SQL: two numbers by their value, a number before any other text, and other text by its characters.
enum ValueRule {
    static func compare(_ one: UnsafeRawBufferPointer, _ other: UnsafeRawBufferPointer) -> Int {
        switch (DecimalText(one), DecimalText(other)) {
        case let (first?, second?): first.compare(second)
        case (_?, nil): -1
        case (nil, _?): 1
        case (nil, nil): compareBytes(one, other)
        }
    }

    private static func compareBytes(_ one: UnsafeRawBufferPointer, _ other: UnsafeRawBufferPointer) -> Int {
        for index in 0 ..< min(one.count, other.count) where one[index] != other[index] { return one[index] < other[index] ? -1 : 1 }
        return one.count - other.count
    }

    /// Texts that the rule calls equal have the same key.
    static func key(_ text: UnsafeRawBufferPointer) -> [UInt8] {
        // No number starts with this byte.
        DecimalText(text)?.key ?? [UInt8(ascii: "t")] + Array(text)
    }

    /// Whether a cell counts as NULL. The file's own text stays as it is.
    static func isMissing(_ text: String, naIsText: Bool) -> Bool { (!naIsText && text == "NA") || text.allSatisfy(\.isWhitespace) }
}
