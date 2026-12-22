import DevDataCore
import DevDrawCore
import Foundation

/// A drawing with changed queries. Only the text of the queries and their stored results is replaced; every other byte stays.
///
/// Each new version is read again with DevDraw's own code, and has to be exactly what DevDraw itself would have made of the drawing.
public struct DrawingSession: DocumentSession {
    /// A query as the user wrote it.
    public struct NewQuery: Equatable, Sendable {
        public var name: String
        /// Empty for the table that is the file itself.
        public var table: String
        public var text: String

        public init(name: String, table: String, text: String) {
            self.name = name
            self.table = table
            self.text = text
        }
    }

    public struct Snapshot: SavableContent {
        fileprivate let bytes: [UInt8]
        fileprivate let state: Int

        public func newBytes(memory _: MemoryGuard) throws -> [UInt8] {
            _ = try DrawingData.read(bytes)
            return bytes
        }
    }

    /// One step, as the only range of bytes that it changed.
    private struct Step: Sendable {
        let state: Int
        let start: Int
        let old: [UInt8]
        let new: [UInt8]

        init(from before: [UInt8], to after: [UInt8], state: Int) {
            self.state = state
            let start = zip(before, after).prefix { $0 == $1 }.count
            let end = min(zip(before.reversed(), after.reversed()).prefix { $0 == $1 }.count, min(before.count, after.count) - start)
            self.start = start
            old = Array(before[start ..< before.count - end])
            new = Array(after[start ..< after.count - end])
        }
    }

    public let originalBytes: [UInt8]
    private(set) var bytes: [UInt8]
    private var savedVersion: [UInt8]
    private var savedState = 0
    private var firstState = 0
    private var lastState = 0
    private var undoSteps: [Step] = []
    private var redoSteps: [Step] = []
    private var drawing: Drawing
    public private(set) var data: DrawingData
    /// The data of the version that was saved last.
    public private(set) var savedData: DrawingData

    public init(bytes: [UInt8]) throws {
        originalBytes = bytes
        self.bytes = bytes
        savedVersion = bytes
        drawing = try DrawingData.read(bytes)
        data = DrawingData(drawing)
        savedData = data
    }

    // MARK: Changes

    /// Why a query cannot be saved, or nil if it can. These are DevDraw's own rules, and one of DevData's: a name that a label uses stays.
    /// - Parameter old: the name of the query that it replaces, or nil for a new one.
    /// - Parameter source: the linked file, or nil if it cannot be read now.
    public func problem(with query: NewQuery, in alias: String, replacing old: String?, source: LinkedSource?) -> String? {
        guard let link = drawing.data.first(where: { $0.alias == alias }) else { return "The drawing has no linked file \"\(alias)\"." }
        if let old, old != query.name, let problem = problemRenaming(old, in: alias) { return problem }
        let new = query.devDraw(from: link.queries.first { $0.name == old })
        if let source { return drawing.data.problem(with: new, alias: alias, replacing: old, source: source.source) }
        if let problem = DataNames.problem(withName: new.name) { return problem }
        if new.name != old, link.queries.contains(where: { $0.name == new.name }) || link.values[new.name] != nil {
            return "\"\(alias).\(new.name)\" is already used."
        }
        do { _ = try TableQuery(new.query) } catch { return error.message }
        return nil
    }

    private func problemRenaming(_ name: String, in alias: String) -> String? {
        let users = labels(using: name, in: alias)
        guard !users.isEmpty else { return nil }
        return "\"\(name)\" cannot get another name, because a label uses %\(alias).\(name)%. Objects: \(users.prefix(5).joined(separator: ", "))"
    }

    /// The IDs of the objects with a text that uses a query. A text with an escaped percent sign counts as well, which can only refuse too much.
    public func labels(using name: String, in alias: String) -> [String] {
        guard let document = try? JSONDocument(bytes) else { return ["?"] }
        var found: [String] = []
        for (text, id) in document.texts(outside: document.member("data", of: document.root)) where text.contains("%\(alias).\(name)%") {
            let id = id ?? "?"
            if !found.contains(id) { found.append(id) }
        }
        return found
    }

    /// Adds a query, or replaces one, and stores its result. Without the linked file the old result stays.
    public mutating func set(_ query: NewQuery, in alias: String, replacing old: String?, source: LinkedSource?) throws {
        if let problem = problem(with: query, in: alias, replacing: old, source: source) { throw DrawingProblem(problem) }
        guard let link = drawing.data.first(where: { $0.alias == alias }) else { return }
        let new = query.devDraw(from: link.queries.first { $0.name == old })
        var result = old.flatMap { link.values[$0] }, expected: [DataLink]?
        if let source {
            expected = drawing.data.setting(new, alias: alias, replacing: old, source: source.source)
            result = expected?.first { $0.alias == alias }?.values[new.name]
        }
        let before = drawing.data
        var changed = try JSONDocument(bytes)
        changed = try JSONDocument(changed.setting(new, in: alias, replacing: old))
        try perform(changed.setting(result, for: new.name, in: alias, replacing: old)) { after in
            if let expected { return after.data == expected }
            guard let link = after.data.first(where: { $0.alias == alias }) else { return false }
            // Apart from this query, everything is as before.
            return link.queries.contains(new) && link.values[new.name] == result
                && after.data.removingQuery(new.name, alias: alias) == before.removingQuery(old ?? new.name, alias: alias)
        }
    }

    public mutating func removeQuery(_ name: String, in alias: String) throws {
        let expected = drawing.data.removingQuery(name, alias: alias)
        guard expected != drawing.data else { return }
        var changed = try JSONDocument(bytes)
        changed = try JSONDocument(changed.removingQuery(name, in: alias))
        try perform(changed.setting(nil, for: name, in: alias, replacing: name)) { $0.data == expected }
    }

    private mutating func perform(_ new: [UInt8], isExpected: (Drawing) -> Bool) throws {
        guard new != bytes else { return }
        guard let after = try? DrawingData.read(new), isExpected(after), try JSONDocument(new).isSame(as: JSONDocument(bytes), outside: "data") else {
            throw DrawingProblem("The drawing was not changed, because the new version did not pass its check.")
        }
        lastState += 1
        undoSteps.append(Step(from: bytes, to: new, state: lastState))
        redoSteps = []
        show(new, after)
    }

    private mutating func show(_ new: [UInt8], _ drawing: Drawing) {
        bytes = new
        self.drawing = drawing
        data = DrawingData(drawing)
    }

    // MARK: Undo

    public var canUndo: Bool { !undoSteps.isEmpty }
    public var canRedo: Bool { !redoSteps.isEmpty }
    private var state: Int { undoSteps.last?.state ?? firstState }

    public mutating func undo() throws {
        guard let step = undoSteps.last else { return }
        let old = replaced(step.start, step.new, with: step.old)
        try show(old, DrawingData.read(old))
        undoSteps.removeLast()
        redoSteps.append(step)
    }

    public mutating func redo() throws {
        guard let step = redoSteps.last else { return }
        let new = replaced(step.start, step.old, with: step.new)
        try show(new, DrawingData.read(new))
        redoSteps.removeLast()
        undoSteps.append(step)
    }

    private func replaced(_ start: Int, _ old: [UInt8], with new: [UInt8]) -> [UInt8] { bytes[..<start] + new + bytes[(start + old.count)...] }

    // MARK: Saving, and surviving a crash

    public var isDirty: Bool { state != savedState }
    public var snapshot: Snapshot { Snapshot(bytes: bytes, state: state) }

    public mutating func markSaved(_ snapshot: Snapshot) {
        savedState = snapshot.state
        savedVersion = snapshot.bytes
        if let data = try? DrawingData(bytes: snapshot.bytes) { savedData = data }
    }

    public struct Record: Codable, Sendable {
        /// Nil if nothing was saved since the drawing was opened.
        let saved: Data?
        let current: Data
    }

    public var record: Record { Record(saved: savedVersion == originalBytes ? nil : Data(savedVersion), current: Data(bytes)) }

    public init(bytes: [UInt8], record: Record, memory _: MemoryGuard) throws {
        try self.init(bytes: bytes)
        if let saved = record.saved { savedVersion = Array(saved) }
        savedData = try DrawingData(bytes: savedVersion)
        let current = Array(record.current)
        try show(current, DrawingData.read(current))
        firstState = 1
        lastState = 1
    }

    public func savedBytes(memory _: MemoryGuard) -> [UInt8] { savedVersion }
}

private extension DrawingSession.NewQuery {
    /// - Parameter old: keeps its fields that DevDraw does not know.
    func devDraw(from old: DataQuery?) -> DataQuery {
        // Strings in a drawing hold no line breaks or tabs.
        let line = String(String.UnicodeScalarView(text.unicodeScalars.map { $0.properties.generalCategory == .control ? " " : $0 }))
        guard var new = old else { return DataQuery(name: name, table: table, query: line) }
        (new.name, new.table, new.query) = (name, table, line)
        return new
    }
}

// MARK: The places in the file

private extension JSONDocument {
    struct Missing: Error {}

    func link(_ alias: String) throws -> Node {
        guard let data = member("data", of: root), let link = children(data).first(where: { member("alias", of: $0).flatMap(string) == alias })
        else { throw Missing() }
        return link
    }

    func query(_ name: String, in link: Node) -> (list: Node, query: Node)? {
        guard let list = member("queries", of: link) else { return nil }
        return children(list).first { member("name", of: $0).flatMap(string) == name }.map { (list, $0) }
    }

    func setting(_ new: DataQuery, in alias: String, replacing old: String?) throws -> [UInt8] {
        let link = try link(alias)
        if let old {
            guard let query = query(old, in: link)?.query, let name = member("name", of: query), let text = member("query", of: query) else { throw Missing() }
            var splices: [Splice] = []
            // A text that stays the same also stays spelled as it is.
            if string(name) != new.name { splices.append(replacing(name, with: Self.literal(new.name))) }
            if string(text) != new.query { splices.append(replacing(text, with: Self.literal(new.query))) }
            switch (member("table", of: query), new.table.isEmpty) {
            case let (table?, true): if string(table) != "" { splices.append(removing(table, from: query)) }
            case let (table?, false): if string(table) != new.table { splices.append(replacing(table, with: Self.literal(new.table))) }
            case (nil, true): break
            case (nil, false): splices.append(inserting(Self.literal("table") + ": " + Self.literal(new.table), into: query, before: text))
            }
            return bytes(with: splices)
        }
        var fields = [("name", new.name)]
        if !new.table.isEmpty { fields.append(("table", new.table)) }
        fields.append(("query", new.query))
        let object = "{" + fields.map { "\(Self.literal($0.0)): \(Self.literal($0.1))" }.joined(separator: ", ") + "}"
        return bytes(with: [adding(object, to: "queries", brackets: ("[", "]"), of: link, before: member("values", of: link))])
    }

    func removingQuery(_ name: String, in alias: String) throws -> [UInt8] {
        guard let (list, query) = try query(name, in: link(alias)) else { throw Missing() }
        return bytes(with: [removing(query, from: list)])
    }

    /// Stores the result of a query. Nil if there is no match, as DevDraw does it.
    func setting(_ result: String?, for name: String, in alias: String, replacing old: String?) throws -> [UInt8] {
        let link = try link(alias), values = member("values", of: link)
        let stored = old.flatMap { old in values.flatMap { member(old, of: $0) } }
        guard let result else { return bytes(with: stored.flatMap { stored in values.map { [removing(stored, from: $0)] } } ?? []) }
        if let stored {
            var splices: [Splice] = []
            if self.name(stored) != name { splices.append(renaming(stored, to: name)) }
            if string(stored) != result { splices.append(replacing(stored, with: Self.literal(result))) }
            return bytes(with: splices)
        }
        // DevDraw keeps the values in the order of their names.
        let next = values.flatMap { children($0).first { self.name($0).map { name.utf8.lexicographicallyPrecedes($0.utf8) } == true } }
        let member = Self.literal(name) + ": " + Self.literal(result)
        if let next, let values { return bytes(with: [inserting(member, into: values, before: next)]) }
        return bytes(with: [adding(member, to: "values", brackets: ("{", "}"), of: link, before: nil)])
    }

    /// Puts something at the end of a list or object of a link, and makes that first if it is missing. The lines are broken as DevDraw does it.
    private func adding(_ item: String, to name: String, brackets: (String, String), of link: Node, before next: Node?) -> Splice {
        let line = newLine(at: link), content = line.map { "\($0)  \(item)\($0)" } ?? item
        guard let container = member(name, of: link) else {
            return inserting(Self.literal(name) + ": " + brackets.0 + content + brackets.1, into: link, before: next)
        }
        return children(container).isEmpty ? replacing(container, with: brackets.0 + content + brackets.1) : inserting(item, into: container, before: nil)
    }
}
