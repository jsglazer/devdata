import DevDataCore
import DevDrawCore
import Foundation

/// A linked data file as DevDraw reads it. It says the same as DevDraw also about files that DevData could read and DevDraw cannot.
public struct LinkedSource: Sendable {
    let source: DataSource

    /// - Parameter path: decides by its extension how the file is read.
    public init(bytes: [UInt8], path: String) throws(DrawingProblem) {
        guard bytes.count <= DataFileAccess.maxSize else { throw .init(DataFileError.tooLarge.message) }
        guard let text = String(validating: bytes, as: UTF8.self) else { throw .init(DataFileError.notText.message) }
        do { source = try DataSource(fileName: path, text: text) } catch { throw .init(error.message) }
    }

    /// Empty for the table that is the file itself.
    public var tables: [String] { source.tables.keys.sorted() }
    public func columns(of table: String) -> [String] { source.tables[table]?.columns ?? [] }

    /// The matches in one text, or nil if there are none.
    public func result(of query: String, table: String) throws(DrawingProblem) -> String? {
        do { return try DataQuery(name: "q", table: table, query: query).evaluate(on: source) } catch { throw .init(error.message) }
    }

    func cells(of query: String, table: String) throws(DrawingProblem) -> [String] {
        guard let table = source.tables[table] else { throw .init("DevDraw cannot use the table “\(table)”.") }
        do { return try TableQuery(query).run(on: table) } catch { throw .init(error.message) }
    }

    /// Where a linked file is.
    /// - Parameter link: relative to the folder of the drawing.
    public static func location(of link: String, in drawing: URL) throws(DrawingProblem) -> URL {
        guard !link.hasPrefix("/") else { throw .init(DataFileError.absolutePath.message) }
        guard DataFile.Kind(fileName: link) != nil else { throw .init(DataFileError.notADataFile.message) }
        return URL(filePath: DataPath.resolve(link, in: DataPath.folder(of: drawing.path)))
    }
}

/// Why something about a drawing cannot be done. The drawing stays as it was.
public struct DrawingProblem: UserProblem, Equatable {
    public let message: String
    init(_ message: String) { self.message = message }
}
