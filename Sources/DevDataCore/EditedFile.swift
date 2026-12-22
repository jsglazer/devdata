/// Why a value cannot be changed as asked. The value stays as it was.
public enum EditProblem: Error, Equatable, Sendable {
    case notEncodable(character: String, encoding: TextEncoding)
    case notANumber(String)
    case notTrueOrFalse(String)
    case isNull
    case isContainer

    public var message: String {
        switch self {
        case let .notEncodable(character, encoding): "“\(character)” cannot be written in this file, because its encoding is \(encoding.rawValue)."
        case let .notANumber(text): "“\(text)” is not a number, and this value is one."
        case let .notTrueOrFalse(text): "“\(text)” is neither true nor false, and this value is one of them."
        case .isNull: "This value is null. Giving it another type is not possible here."
        case .isContainer: "This value holds other values. Change those instead."
        }
    }
}

/// An opened file and the new values that are not saved yet.
public struct EditedFile: Sendable {
    public struct Edit: Sendable {
        public let old: String
        public let new: String
        /// What replaces the value's bytes in the file.
        let bytes: [UInt8]
    }

    public let original: DataFile
    public private(set) var edits: [ValueID: Edit] = [:]

    public init(_ original: DataFile) { self.original = original }

    public func string(_ id: ValueID) -> String { edits[id]?.new ?? original.string(id) }

    /// Changes one value. A number stays a number and text stays text. Going back to the original text removes the edit.
    public mutating func set(_ id: ValueID, to new: String) throws(EditProblem) {
        let old = original.string(id)
        guard ExactText(new) != ExactText(old) else { edits[id] = nil; return }
        switch try original.encoding.encode(original.fileText(id, for: new)) {
        case let .success(bytes): edits[id] = Edit(old: old, new: new, bytes: bytes)
        case let .failure(problem): throw .notEncodable(character: String(problem.scalar), encoding: original.encoding)
        }
    }

    /// The original bytes with only the edited values replaced, read again and checked. This is the only way new file content is made.
    func composed(memory: MemoryGuard = .unlimited) throws -> DataFile {
        let places = edits.map { (id: $0.key, range: original.text.byteRange(original.range(of: $0.key)), bytes: $0.value.bytes) }
            .sorted { $0.range.lowerBound < $1.range.lowerBound }
        let size = places.reduce(original.bytes.count) { $0 + $1.bytes.count - $1.range.count }
        try memory.require(size)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(size)
        var copied = 0
        for place in places {
            bytes += original.bytes[copied ..< place.range.lowerBound]
            bytes += place.bytes
            copied = place.range.upperBound
        }
        bytes += original.bytes[copied...]

        let result = try DataFile(bytes: bytes, options: original.options, memory: memory)
        let isExact = result.valueCount == original.valueCount && edits.allSatisfy { ExactText(result.string($0.key)) == ExactText($0.value.new) }
        guard isExact else { throw SaveProblem.checkFailed }
        return result
    }
}

private extension DataFile {
    /// A new value as it is written in the file, with quotes and escapes.
    func fileText(_ id: ValueID, for new: String) throws(EditProblem) -> String {
        switch content {
        case let .csv(index):
            return index.fieldText(for: new, wasQuoted: startsWithQuote(id))
        case let .json(index, _):
            switch index.kind(id.number, in: text) {
            case .string: return JSONIndex.literal(new)
            case .number:
                guard JSONIndex.isNumber(new) else { throw .notANumber(new) }
                return new
            case .bool:
                guard new == "true" || new == "false" else { throw .notTrueOrFalse(new) }
                return new
            case .null: throw .isNull
            case .object, .array: throw .isContainer
            }
        }
    }

    private func startsWithQuote(_ id: ValueID) -> Bool {
        let range = range(of: id)
        return !range.isEmpty && text[range.lowerBound] == ASCII.quote
    }
}
