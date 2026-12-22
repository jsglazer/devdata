/// The encodings DevData can read and write back exactly.
public enum TextEncoding: String, CaseIterable, Sendable {
    case utf8 = "UTF-8"
    case utf16LittleEndian = "UTF-16 (little endian)"
    case utf16BigEndian = "UTF-16 (big endian)"
    case windows1252 = "Windows-1252"
    case latin1 = "Latin-1"

    /// Bytes per code unit.
    var width: Int { self == .utf16LittleEndian || self == .utf16BigEndian ? 2 : 1 }

    var byteOrderMark: [UInt8] {
        switch self {
        case .utf8: [0xEF, 0xBB, 0xBF]
        case .utf16LittleEndian: [0xFF, 0xFE]
        case .utf16BigEndian: [0xFE, 0xFF]
        case .windows1252, .latin1: []
        }
    }

    /// Finds the encoding, or throws `encodingUnclear` with the possible ones.
    static func detect(_ bytes: [UInt8]) throws -> TextEncoding {
        if bytes.starts(with: [0xFF, 0xFE, 0, 0]) || bytes.starts(with: [0, 0, 0xFE, 0xFF]) {
            throw OpenProblem.unsupported("UTF-32 files are not supported.")
        }
        for encoding in [TextEncoding.utf8, .utf16LittleEndian, .utf16BigEndian] where bytes.starts(with: encoding.byteOrderMark) { return encoding }
        // Zero bytes in a file without a mark usually mean UTF-16, but that is a guess, so the user decides.
        let hasZero = bytes.contains(0)
        if !hasZero, TextEncoding.utf8.firstInvalidByte(in: bytes) == nil { return .utf8 }
        let candidates: [TextEncoding] = hasZero ? [.utf16LittleEndian, .utf16BigEndian, .utf8] : [.windows1252, .latin1]
        throw OpenProblem.encodingUnclear(candidates.filter { $0.firstInvalidByte(in: bytes) == nil })
    }

    /// The position of the first byte that has no exact meaning in this encoding.
    func firstInvalidByte(in bytes: [UInt8]) -> Int? {
        bytes.withUnsafeBytes { raw in
            switch self {
            case .latin1: nil
            case .windows1252: raw.firstIndex { Self.windows1252Undefined.contains($0) }
            case .utf8: Self.firstInvalidUTF8(raw)
            case .utf16LittleEndian: Self.firstInvalidUTF16(raw, low: 0)
            case .utf16BigEndian: Self.firstInvalidUTF16(raw, low: 1)
            }
        }
    }

    private static func firstInvalidUTF8(_ raw: UnsafeRawBufferPointer) -> Int? {
        func isContinuation(_ index: Int, _ range: ClosedRange<UInt8> = 0x80 ... 0xBF) -> Bool { index < raw.count && range.contains(raw[index]) }
        var index = 0
        while index < raw.count {
            // Eight ASCII bytes at a time.
            if index + 8 <= raw.count, raw.loadUnaligned(fromByteOffset: index, as: UInt64.self) & 0x8080_8080_8080_8080 == 0 { index += 8; continue }
            let length: Int
            switch raw[index] {
            case 0 ... 0x7F: length = 1
            case 0xC2 ... 0xDF where isContinuation(index + 1): length = 2
            case 0xE0 where isContinuation(index + 1, 0xA0 ... 0xBF) && isContinuation(index + 2): length = 3
            case 0xED where isContinuation(index + 1, 0x80 ... 0x9F) && isContinuation(index + 2): length = 3
            case 0xE1 ... 0xEC where isContinuation(index + 1) && isContinuation(index + 2): length = 3
            case 0xEE ... 0xEF where isContinuation(index + 1) && isContinuation(index + 2): length = 3
            case 0xF0 where isContinuation(index + 1, 0x90 ... 0xBF) && isContinuation(index + 2) && isContinuation(index + 3): length = 4
            case 0xF4 where isContinuation(index + 1, 0x80 ... 0x8F) && isContinuation(index + 2) && isContinuation(index + 3): length = 4
            case 0xF1 ... 0xF3 where isContinuation(index + 1) && isContinuation(index + 2) && isContinuation(index + 3): length = 4
            default: return index
            }
            index += length
        }
        return nil
    }

    private static func firstInvalidUTF16(_ raw: UnsafeRawBufferPointer, low: Int) -> Int? {
        var index = 0
        func unit(_ at: Int) -> UInt16 { UInt16(raw[at + low]) | UInt16(raw[at + 1 - low]) << 8 }
        while index + 1 < raw.count {
            let first = unit(index)
            if UTF16.isTrailSurrogate(first) { return index }
            if UTF16.isLeadSurrogate(first) {
                guard index + 3 < raw.count, UTF16.isTrailSurrogate(unit(index + 2)) else { return index }
                index += 2
            }
            index += 2
        }
        return index < raw.count ? index : nil
    }

    /// Exact text of the bytes, or nil if they are not valid. Never substitutes a character.
    func decode(_ bytes: ArraySlice<UInt8>) -> String? {
        switch self {
        case .utf8:
            return String(validating: bytes, as: UTF8.self)
        case .utf16LittleEndian, .utf16BigEndian:
            guard bytes.count.isMultiple(of: 2) else { return nil }
            let low = self == .utf16LittleEndian ? 0 : 1
            let units = stride(from: bytes.startIndex, to: bytes.endIndex, by: 2).map { UInt16(bytes[$0 + low]) | UInt16(bytes[$0 + 1 - low]) << 8 }
            return String(validating: units, as: UTF16.self)
        case .latin1:
            var text = String.UnicodeScalarView()
            for byte in bytes { text.append(Unicode.Scalar(byte)) }
            return String(text)
        case .windows1252:
            var text = String.UnicodeScalarView()
            for byte in bytes {
                guard let scalar = Self.windows1252Scalar(byte) else { return nil }
                text.append(scalar)
            }
            return String(text)
        }
    }

    /// The text's bytes, or the first character this encoding cannot hold.
    func encode(_ text: String) -> Result<[UInt8], UnencodableCharacter> {
        switch self {
        case .utf8:
            return .success(Array(text.utf8))
        case .utf16LittleEndian:
            return .success(text.utf16.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8(truncatingIfNeeded: $0 >> 8)] })
        case .utf16BigEndian:
            return .success(text.utf16.flatMap { [UInt8(truncatingIfNeeded: $0 >> 8), UInt8(truncatingIfNeeded: $0)] })
        case .latin1, .windows1252:
            var bytes: [UInt8] = []
            for scalar in text.unicodeScalars {
                guard let byte = singleByte(scalar) else { return .failure(UnencodableCharacter(scalar: scalar)) }
                bytes.append(byte)
            }
            return .success(bytes)
        }
    }

    private func singleByte(_ scalar: Unicode.Scalar) -> UInt8? {
        if self == .windows1252, scalar.value != 0, let index = Self.windows1252High.firstIndex(of: scalar.value) { return UInt8(0x80 + index) }
        let isDirect = scalar.value < 0x80 || (scalar.value <= 0xFF && (self == .latin1 || scalar.value >= 0xA0))
        return isDirect ? UInt8(scalar.value) : nil
    }

    private static func windows1252Scalar(_ byte: UInt8) -> Unicode.Scalar? {
        guard (0x80 ... 0x9F).contains(byte) else { return Unicode.Scalar(byte) }
        let value = windows1252High[Int(byte) - 0x80]
        return value == 0 ? nil : Unicode.Scalar(value)
    }

    private static let windows1252Undefined: [UInt8] = [0x81, 0x8D, 0x8F, 0x90, 0x9D]

    /// Unicode values of the bytes 0x80 to 0x9F. Zero: not defined.
    private static let windows1252High: [UInt32] = [
        0x20AC, 0, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0, 0x017D, 0,
        0, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0, 0x017E, 0x0178,
    ]
}

struct UnencodableCharacter: Error { let scalar: Unicode.Scalar }

/// Text compared by its exact content. Swift's own `==` treats `é` as one character and as `e` plus an accent as equal, which would lose such an edit.
struct ExactText: Hashable, Sendable {
    let utf8: [UInt8]
    init(_ text: String) { utf8 = Array(text.utf8) }
}
