import DevDataCore
import DevDataSQL
import DevDrawCore

/// A SELECT as a DevDraw query, offered only if DevDraw's own code gives the same cells for this file as SQL does.
public struct DevDrawCopy: Equatable, Sendable {
    public let text: String
    /// The table that has to be chosen in DevDraw. Empty if the file itself is the table.
    public let table: String
    /// How many cells were compared.
    public let count: Int

    /// Call it in a background task.
    /// - Throws: a problem that names the part that prevents it.
    public init(_ sql: String, in file: EditedFile, naIsText: Bool = false, memory: MemoryGuard = .unlimited) throws {
        let query = try DevDrawQuery(sql, for: file.hasOtherColumns ? file.composed(memory: memory) : file.original)
        guard !naIsText else { throw DrawingProblem("In DevDraw NA is always missing. Turn on “NA is missing” first.") }
        let bytes = try file.newBytes(memory: memory)
        // DevDraw makes a text of each cell.
        try memory.require(bytes.count * 12)
        let source: LinkedSource
        do { source = try LinkedSource(bytes: bytes, path: "data.\(file.original.kind.rawValue)") } catch {
            throw DrawingProblem("DevDraw cannot read this file. \(error.message)")
        }
        if file.original.separator == .semicolon { throw DrawingProblem("DevDraw reads only CSV files with commas, and this one has semicolons.") }
        // Strings in a drawing hold no line breaks or tabs.
        guard !query.text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            throw DrawingProblem("A DevDraw query cannot hold a line break or tab inside quotes.")
        }
        try Task.checkCancellation()
        let theirs = try source.cells(of: query.text, table: query.table)
        let mine = try SQL.select(sql, in: file, memory: memory)
        if query.sortsMissingFirst, (0 ..< mine.rowCount).contains(where: { mine.text(row: $0, column: 0) == nil }) {
            throw DrawingProblem("SQL puts missing values first and DevDraw puts them last. Add NULLS LAST after ORDER BY.")
        }
        guard mine.rowCount == theirs.count else {
            throw DrawingProblem("DevDraw would find \(theirs.count) cells and SQL finds \(mine.rowCount), because they do not compare all values alike.")
        }
        for row in 0 ..< mine.rowCount where !Self.isSame(mine.text(row: row, column: 0), theirs[row]) {
            let sql = mine.text(row: row, column: 0).map { "“\($0)”" } ?? "NULL"
            throw DrawingProblem("DevDraw would give another result: cell \(row + 1) would be “\(theirs[row])” instead of \(sql).")
        }
        (text, table, count) = (query.text, query.table, theirs.count)
    }

    /// NULL is what SQL makes of a blank cell or NA, and DevDraw shows such a cell as it is in the file.
    static func isSame(_ mine: String?, _ theirs: String) -> Bool {
        guard let mine else { return theirs == "NA" || theirs.allSatisfy(\.isWhitespace) }
        return mine.utf8.elementsEqual(theirs.utf8)
    }
}
