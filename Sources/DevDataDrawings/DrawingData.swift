import DevDataCore
import DevDrawCore

/// The linked data files of a DevDraw drawing and their queries, read with DevDraw's own code.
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
        /// What it found when the drawing was updated last. Nil if there was no match.
        public let result: String?
        /// Why DevDraw cannot run it, or nil if it is well formed. Whether its columns exist is not checked.
        public let problem: String?

        public var id: String { name }

        /// What "Copy as DevDraw query" copies, or nil if DevDraw would refuse it.
        public var devDrawText: String? { problem == nil ? text : nil }
    }

    /// In the order of the drawing.
    public let files: [LinkedFile]

    public static func isDrawing(fileName: String) -> Bool { fileName.lowercased().hasSuffix(".devdraw") }

    public init(bytes: [UInt8]) throws(OpenProblem) { try self.init(Self.read(bytes)) }

    init(_ drawing: Drawing) {
        files = drawing.data.map { link in
            LinkedFile(alias: link.alias, path: link.path, queries: link.queries.map { Query($0, result: link.values[$0.name]) })
        }
    }

    /// One part of a query that differs between two versions of a drawing.
    public struct Change: Equatable, Sendable, Identifiable {
        /// As it is used in a label, such as `results.se_x`.
        public let key: String
        public let part: String
        /// Nil if there is none.
        public let old: String?
        public let new: String?
        public var id: String { "\(key) \(part)" }
    }

    /// The linked files themselves are the same in both, because DevData changes only their queries.
    public func changes(to other: DrawingData) -> [Change] {
        zip(files, other.files).flatMap { old, new in
            let names = old.queries.map(\.name) + new.queries.map(\.name).filter { name in !old.queries.contains { $0.name == name } }
            return names.flatMap { name in
                let before = old.queries.first { $0.name == name }, after = new.queries.first { $0.name == name }
                let parts = [("Query", before?.text, after?.text), ("Table", before?.table, after?.table), ("Stored result", before?.result, after?.result)]
                return parts.filter { $0.1 != $0.2 && ($0.1 ?? "", $0.2 ?? "") != ("", "") }
                    .map { Change(key: "\(old.alias).\(name)", part: $0.0, old: $0.1, new: $0.2) }
            }
        }
    }

    static func read(_ bytes: [UInt8]) throws(OpenProblem) -> Drawing {
        let result = DrawingReader.read(bytes)
        guard let drawing = result.drawing else {
            throw .unsupported(result.issues.first { $0.severity == .unreadable }?.text ?? "The drawing cannot be read.")
        }
        // DevDraw sets the whole list aside if any part of it is damaged. That must not look like a drawing without data.
        if drawing.data.isEmpty, let issue = result.issues.first(where: { $0.objectID == nil && $0.message.hasPrefix("\"data\" ") }) {
            throw .unsupported("DevDraw cannot use the linked data of this drawing. " + issue.text)
        }
        return drawing
    }
}

private extension DrawingData.Query {
    init(_ query: DataQuery, result: String?) {
        var problem: String?
        do { _ = try TableQuery(query.query) } catch { problem = error.message }
        self.init(name: query.name, table: query.table, text: query.query, result: result, problem: problem)
    }
}
