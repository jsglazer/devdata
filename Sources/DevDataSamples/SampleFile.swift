/// A random number generator with a fixed seed, so the same file is made every time.
public struct SeededGenerator: RandomNumberGenerator, Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }

    /// SplitMix64.
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// A large table of 10 columns. The first column is the row's own number, so a misplaced row is easy to see.
public struct SampleFile: Sendable {
    public enum Format: Sendable { case csv, json }

    public static let columns = ["id", "state", "county", "year", "amount", "rate", "code", "note", "status", "score"]

    private static let states = ["MS", "VA", "TX", "CA", "NY", "OH", "WA", "FL"]
    private static let counties = ["Hinds", "Fairfax", "Travis", "Kern", "Erie", "Doña Ana", "King", "Leon"]
    private static let notes = ["checked", "sent back, then approved", "said \"later\"", "", "see page 4", "naïve estimate", "NA", "two\nlines"]
    private static let statuses = ["open", "closed", "NA", ""]

    private let format: Format
    private let rows: Int

    public init(_ format: Format, rows: Int) {
        self.format = format
        self.rows = rows
    }

    /// Makes the file in pieces of about 1 MB, so that making it needs little memory.
    public func write(to output: ([UInt8]) throws -> Void) rethrows {
        var random = SeededGenerator(seed: 20_261_221)
        var piece: [UInt8] = []
        piece.reserveCapacity(1 << 21)
        piece += (format == .csv ? Self.columns.joined(separator: ",") + "\n" : "[\n").utf8
        for row in 1 ... rows {
            let numbers = ["\(row)", "\(Int.random(in: 1990 ... 2026, using: &random))", Self.decimal(2, &random), "0.\(Self.decimal(4, &random).suffix(4))"]
            let texts = [
                Self.pick(Self.states, &random), Self.pick(Self.counties, &random), "00\(Int.random(in: 1 ... 9, using: &random))",
                Self.pick(Self.notes, &random), Self.pick(Self.statuses, &random), Self.decimal(1, &random),
            ]
            let values = format == .csv ? texts.map(Self.field) : texts.map(Self.literal)
            let line = [numbers[0], values[0], values[1], numbers[1], numbers[2], numbers[3], values[2], values[3], values[4], values[5]]
            if format == .csv {
                piece += line.joined(separator: ",").utf8
            } else {
                piece += "  {\(zip(Self.columns, line).map { "\"\($0)\": \($1)" }.joined(separator: ", "))}\(row < rows ? "," : "")".utf8
            }
            piece.append(0x0A)
            if piece.count >= 1 << 20 { try output(piece); piece.removeAll(keepingCapacity: true) }
        }
        if format == .json { piece += "]\n".utf8 }
        try output(piece)
    }

    private static func pick(_ values: [String], _ random: inout SeededGenerator) -> String { values[Int.random(in: 0 ..< values.count, using: &random)] }

    private static func decimal(_ places: Int, _ random: inout SeededGenerator) -> String {
        let digits = String(Int.random(in: 0 ..< 10_000_000, using: &random))
        let padded = String(repeating: "0", count: max(0, places + 1 - digits.count)) + digits
        return "\(padded.dropLast(places)).\(padded.suffix(places))"
    }

    private static func field(_ text: String) -> String {
        guard text.utf8.contains(where: { $0 == 0x2C || $0 == 0x22 || $0 == 0x0A }) else { return text }
        return "\"" + text.split(separator: "\"", omittingEmptySubsequences: false).joined(separator: "\"\"") + "\""
    }

    private static func literal(_ text: String) -> String {
        "\"" + text.split(separator: "\"", omittingEmptySubsequences: false).joined(separator: "\\\"").split(separator: "\n").joined(separator: "\\n") + "\""
    }
}
