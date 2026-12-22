import Foundation

/// Why a filter cannot be used. The table stays as it is.
public enum FilterProblem: Error, Equatable, Sendable {
    case notAPattern
    /// The search was given up inside this row, so whether it matches is not known.
    case tooComplex(row: Int)

    public var message: String {
        switch self {
        case .notAPattern: "This is not a complete regular expression."
        case let .tooComplex(row): "This expression is too complex for the long text in row \(row)."
        }
    }
}

/// Finds the rows with a cell that matches a regular expression. Each cell is searched on its own: `^` and `$` are its start and end.
public struct RowFilter: Sendable {
    private static let chunk = 4096

    private let expression: NSRegularExpression
    private let column: Int?
    /// The engine lets a lookbehind see the text before the searched range, which is another cell.
    private let looksBehind: Bool

    /// - Parameter column: the only column to search, or nil for all.
    public init(pattern: String, column: Int? = nil, ignoresCase: Bool = true) throws(FilterProblem) {
        do { expression = try NSRegularExpression(pattern: pattern, options: ignoresCase ? [.caseInsensitive] : []) } catch { throw .notAPattern }
        self.column = column
        looksBehind = pattern.contains("(?<=") || pattern.contains("(?<!")
    }

    /// The positions of the matching rows, in order. Works on all processor cores, and stops soon after the task is cancelled, even inside one slow cell.
    public func positions(in file: EditedFile) async throws -> [Int] {
        let starts = Array(stride(from: 0, to: file.rowCount, by: Self.chunk))
        return try await withThrowingTaskGroup(of: (Int, [Int]).self) { group in
            for (number, start) in starts.enumerated() {
                group.addTask { try (number, search(start ..< min(start + Self.chunk, file.rowCount), in: file)) }
            }
            var found: [[Int]] = Array(repeating: [], count: starts.count)
            for try await (number, positions) in group { found[number] = positions }
            return found.flatMap(\.self)
        }
    }

    private func search(_ positions: Range<Int>, in file: EditedFile) throws -> [Int] {
        try Task.checkCancellation()
        let columns = column.map { $0 ..< $0 + 1 } ?? 0 ..< file.columnCount
        // The cells one after another in one text, because making a separate object for each would take most of the time.
        var units: [UInt16] = []
        var cells: [(position: Int, range: NSRange)] = []
        for position in positions {
            let row = file.row(at: position)
            for column in columns {
                guard let text = file.text(row, column: column) else { continue }
                let start = units.count
                units += text.utf16
                cells.append((position, NSRange(location: start, length: units.count - start)))
            }
        }
        let text = NSString(characters: units, length: units.count)
        let whole = text as String
        var found: [Int] = []
        for cell in cells where found.last != cell.position {
            let isMatch = try looksBehind
                ? matches(text.substring(with: cell.range), NSRange(location: 0, length: cell.range.length), row: cell.position + 1)
                : matches(whole, cell.range, row: cell.position + 1)
            if isMatch { found.append(cell.position) }
        }
        return found
    }

    private func matches(_ text: String, _ range: NSRange, row: Int) throws -> Bool {
        var isFound = false, isCancelled = false, isGivenUp = false
        expression.enumerateMatches(in: text, options: [.reportProgress, .reportCompletion], range: range) { match, flags, stop in
            if match != nil { isFound = true; stop.pointee = true }
            // The engine only says here that it ran out of space. Without this the row would count as not matching.
            if flags.contains(.internalError) { isGivenUp = true }
            if flags.contains(.progress), Task.isCancelled { isCancelled = true; stop.pointee = true }
        }
        if isCancelled { throw CancellationError() }
        if isGivenUp, !isFound { throw FilterProblem.tooComplex(row: row) }
        return isFound
    }
}
