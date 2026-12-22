import DevDataCore
import DevDrawCore

/// The linked data files of a DevDraw drawing and their queries, read with DevDraw's own code. The drawing is never changed.
public struct DrawingData: Equatable, Sendable {
    public struct LinkedFile: Equatable, Sendable, Identifiable {
        /// The first part of `%alias.name%` in a label. Every file of a drawing has its own.
        public let alias: String
        /// As it is written in the drawing: relative to the drawing's folder.
        public let path: String
        public let queries: [Query]

        public var id: String { alias }
    }

    public struct Query: Equatable, Sendable, Identifiable {
        public let name: String
        /// Empty if the file itself is the table.
        public let table: String
        /// Exactly as it is in the drawing.
        public let text: String
        /// Why DevDraw cannot run it, or nil if it is well formed. Whether its columns exist is not checked.
        public let problem: String?

        public var id: String { name }

        /// What "Copy as DevDraw query" copies, or nil if DevDraw would refuse it.
        public var devDrawText: String? { problem == nil ? text : nil }
    }

    /// In the order of the drawing.
    public let files: [LinkedFile]

    public static func isDrawing(fileName: String) -> Bool { fileName.lowercased().hasSuffix(".devdraw") }

    public init(bytes: [UInt8]) throws(OpenProblem) {
        let result = DrawingReader.read(bytes)
        guard let drawing = result.drawing else {
            throw .unsupported(result.issues.first { $0.severity == .unreadable }?.text ?? "The drawing cannot be read.")
        }
        // DevDraw sets the whole list aside if any part of it is damaged. That must not look like a drawing without data.
        if drawing.data.isEmpty, let issue = result.issues.first(where: { $0.objectID == nil && $0.message.hasPrefix("\"data\" ") }) {
            throw .unsupported("DevDraw cannot use the linked data of this drawing. " + issue.text)
        }
        files = drawing.data.map { link in
            LinkedFile(alias: link.alias, path: link.path, queries: link.queries.map(Query.init))
        }
    }
}

private extension DrawingData.Query {
    init(_ query: DataQuery) {
        var problem: String?
        do { _ = try TableQuery(query.query) } catch { problem = error.message }
        self.init(name: query.name, table: query.table, text: query.query, problem: problem)
    }
}
