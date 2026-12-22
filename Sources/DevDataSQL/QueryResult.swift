import DevDataCore

/// The rows that a SELECT found. All texts are in one block of memory, so there is no object per cell.
public struct QueryResult: Sendable {
    /// More than this is no longer something to look at, and an endless query has to stop somewhere.
    static let largestSize = 1_000_000_000

    public let columns: [String]
    /// What the user should know about the statement.
    public let notes: [String]
    public private(set) var rowCount = 0
    private var bytes: [UInt8] = []
    /// Where each cell ends, times two. Plus one for NULL.
    private var ends: [Int] = []

    init(columns: [String], notes: [String] = []) {
        self.columns = columns
        self.notes = notes
    }

    mutating func append(_ text: UnsafeRawBufferPointer?) {
        if let text { bytes.append(contentsOf: text) }
        ends.append(bytes.count * 2 + (text == nil ? 1 : 0))
    }

    mutating func endRow() throws {
        rowCount += 1
        guard bytes.count + ends.count * MemoryLayout<Int>.size < Self.largestSize else {
            throw SQLProblem("The result is too large to show. Select fewer rows or columns.")
        }
    }

    /// The text of a cell, or nil for NULL.
    public func text(row: Int, column: Int) -> String? {
        let cell = row * columns.count + column
        guard ends[cell] & 1 == 0 else { return nil }
        // SQLite was asked for UTF-8, but `char` and `substr` could cut a character in two.
        return String(validating: bytes[(cell > 0 ? ends[cell - 1] >> 1 : 0) ..< ends[cell] >> 1], as: UTF8.self) ?? "(not a text)"
    }

    /// The start of a cell on one line, for the grid.
    public func preview(row: Int, column: Int) -> String? { text(row: row, column: column).map { DataFile.preview($0, limit: 200) } }
}

/// Why a statement cannot run. Nothing was changed.
public struct SQLProblem: UserProblem, Equatable, Sendable {
    public let message: String
    package init(_ message: String) { self.message = message }
}
