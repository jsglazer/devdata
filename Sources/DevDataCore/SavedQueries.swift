import Foundation

/// An SQL statement that the user has given a name.
public struct SavedQuery: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var name: String
    public var sql: String
    public var changed: Date

    public init(id: UUID = UUID(), name: String, sql: String, changed: Date) {
        self.id = id
        self.name = name
        self.sql = sql
        self.changed = changed.wholeSecond
    }
}

/// What tells one data file from another. A path differs on each device and the content changes with every edit, so no single clue is enough.
public struct FileClues: Codable, Equatable, Sendable {
    public var name: String
    /// Where the file is or was, inside a sync folder where possible, see `SyncPlace`.
    public var places: [String]
    public var columns: [String]

    public init(name: String, places: [String], columns: [String]) {
        self.name = name
        self.places = places
        self.columns = columns
    }

    public init(path: String, columns: [String]) {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        self.init(name: name.precomposedStringWithCanonicalMapping, places: SyncPlace.of(path).map { [$0] } ?? [], columns: columns)
    }
}

/// The saved queries of one data file, which are one small file of their own.
public struct QueryCollection: Codable, Equatable, Sendable, Identifiable {
    /// A file with a higher number was written by a newer DevData. It is left alone.
    public static let currentFormat = 1

    public let format: Int
    public let id: UUID
    public var file: FileClues
    /// When the clues were changed last.
    public var fileChanged: Date
    /// By name.
    public private(set) var queries: [SavedQuery]

    public init(id: UUID = UUID(), file: FileClues, fileChanged: Date, queries: [SavedQuery] = []) {
        format = Self.currentFormat
        self.id = id
        self.file = file
        self.fileChanged = fileChanged.wholeSecond
        self.queries = queries.sorted(by: Self.isBefore)
    }

    private static func isBefore(_ one: SavedQuery, _ other: SavedQuery) -> Bool { (one.name, one.id.uuidString) < (other.name, other.id.uuidString) }

    public func query(named name: String) -> SavedQuery? { queries.first { $0.name == name } }

    /// Adds a query, or changes the one with the same ID.
    public mutating func set(_ query: SavedQuery) {
        queries.removeAll { $0.id == query.id }
        queries.append(query)
        queries.sort(by: Self.isBefore)
    }

    public mutating func remove(_ id: UUID) { queries.removeAll { $0.id == id } }

    /// Notes where the file is now and what it looks like. Earlier places stay, because another device may still have it there.
    public mutating func note(_ clues: FileClues, at date: Date) {
        let new = FileClues(name: clues.name, places: file.places + clues.places.filter { !file.places.contains($0) }, columns: clues.columns)
        guard new != file else { return }
        file = new
        fileChanged = date.wholeSecond
    }

    /// Forgets a place that turned out to belong to another file.
    public mutating func forget(places: [String], at date: Date) {
        guard file.places.contains(where: places.contains) else { return }
        file.places.removeAll(where: places.contains)
        fileChanged = date.wholeSecond
    }
}

private extension Date {
    /// As the date is written in a file, so that it reads back the same.
    var wholeSecond: Date { Date(timeIntervalSince1970: timeIntervalSince1970.rounded(.down)) }
}

// MARK: Two devices

public extension QueryCollection {
    /// Joins what two devices made of the same collection. The order of the two makes no difference, so both devices get the same result.
    ///
    /// A query that both have changed stays twice: the later one keeps its name, and the other one gets a number. A change wins over a deletion.
    /// - Parameter base: what one of them started from, or nil if it is not known. A query that is still as it was there has not been changed.
    /// - Parameter countsDeletions: whether both started from the base. Otherwise a query that is missing may never have been there, and it stays.
    static func merged(_ one: QueryCollection, _ other: QueryCollection, base: QueryCollection?, countsDeletions: Bool = true) -> QueryCollection {
        func index(_ collection: QueryCollection?) -> [UUID: SavedQuery] {
            Dictionary(collection?.queries.map { ($0.id, $0) } ?? []) { first, _ in first }
        }
        let first = index(one), second = index(other), old = index(base)
        var queries: [SavedQuery] = []
        for id in Set(first.keys).union(second.keys).sorted(by: { $0.uuidString < $1.uuidString }) {
            switch (first[id], second[id]) {
            case let (mine?, theirs?):
                if mine == theirs || theirs == old[id] { queries.append(mine) } else if mine == old[id] { queries.append(theirs) } else {
                    let (winner, loser) = isLater(mine, theirs) ? (mine, theirs) : (theirs, mine)
                    queries.append(winner)
                    // Only the date differs.
                    if winner.name == loser.name, winner.sql == loser.sql { break }
                    queries.append(SavedQuery(id: derivedID(loser), name: loser.name, sql: loser.sql, changed: loser.changed))
                }
            case let (only?, nil), let (nil, only?):
                // Deleted on one device and not changed on the other.
                if !countsDeletions || only != old[id] { queries.append(only) }
            case (nil, nil): break
            }
        }
        let clues = mergedClues(one, other, base: base)
        return QueryCollection(id: one.id, file: clues.file, fileChanged: clues.changed, queries: withDifferentNames(queries))
    }

    private static func isLater(_ one: SavedQuery, _ other: SavedQuery) -> Bool {
        (one.changed.timeIntervalSince1970, one.sql, one.name) > (other.changed.timeIntervalSince1970, other.sql, other.name)
    }

    private static func mergedClues(_ one: QueryCollection, _ other: QueryCollection, base: QueryCollection?) -> (file: FileClues, changed: Date) {
        if one.file == other.file || other.file == base?.file { return (one.file, max(one.fileChanged, other.fileChanged)) }
        if one.file == base?.file { return (other.file, max(one.fileChanged, other.fileChanged)) }
        let isFirst = (one.fileChanged.timeIntervalSince1970, one.file.name, one.file.columns.joined(separator: "\n"))
            > (other.fileChanged.timeIntervalSince1970, other.file.name, other.file.columns.joined(separator: "\n"))
        var file = isFirst ? one.file : other.file
        let known = Set(base?.file.places ?? []), both = Set(one.file.places).intersection(other.file.places)
        file.places = Set(one.file.places).union(other.file.places).filter { both.contains($0) || !known.contains($0) }.sorted()
        return (file, max(one.fileChanged, other.fileChanged))
    }

    /// The later of two queries with the same name keeps it. The others become `name (2)`.
    private static func withDifferentNames(_ queries: [SavedQuery]) -> [SavedQuery] {
        var used = Set(queries.map(\.name)), seen: Set<String> = []
        return queries.sorted { isLater($0, $1) || (!isLater($1, $0) && $0.id.uuidString < $1.id.uuidString) }.map { query in
            guard !seen.insert(query.name).inserted else { return query }
            var query = query, number = 2
            while used.contains("\(query.name) (\(number))") { number += 1 }
            query.name = "\(query.name) (\(number))"
            used.insert(query.name)
            seen.insert(query.name)
            return query
        }
    }

    /// The same on every device, so that two devices that resolve the same conflict do not make two copies.
    private static func derivedID(_ query: SavedQuery) -> UUID {
        func hash(_ seed: UInt64) -> UInt64 {
            "\(query.id.uuidString)\n\(query.name)\n\(query.sql)".utf8.reduce(seed) { ($0 ^ UInt64($1)) &* 0x100_0000_01B3 }
        }
        let bytes = [hash(0xCBF2_9CE4_8422_2325), hash(0x9E37_79B9_7F4A_7C15)].flatMap { half in (0 ..< 8).map { UInt8(truncatingIfNeeded: half >> ($0 * 8)) } }
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15],
        ))
    }
}
