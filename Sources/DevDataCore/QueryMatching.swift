import Foundation

/// Where a file is, written so that it is the same on each device: `Dropbox:data/results.csv` instead of a path that starts with a user name.
public enum SyncPlace {
    /// Nil if the path says nothing that would hold on another device, as on iPhone and iPad.
    public static func of(_ path: String) -> String? {
        let parts = path.precomposedStringWithCanonicalMapping.split(separator: "/").map(String.init)
        func place(_ root: String, after index: Int) -> String? {
            index + 1 < parts.count ? "\(root):\(parts[(index + 1)...].joined(separator: "/"))" : nil
        }
        if let index = following(["Library", "CloudStorage"], in: parts) { return place(provider(parts[index]), after: index) }
        if let index = following(["Library", "Mobile Documents"], in: parts) { return place("iCloud", after: index - 1) }
        switch parts.first {
        // Where Dropbox was before macOS 12.
        case "Users" where parts.count > 3 && provider(parts[2]) == "Dropbox": return place("Dropbox", after: 2)
        case "Users": return place("home", after: 1)
        case "Volumes": return place("disk", after: 0)
        default: return nil
        }
    }

    /// The position after two folders in a row.
    private static func following(_ folders: [String], in parts: [String]) -> Int? {
        parts.indices.first { $0 + 2 < parts.count && Array(parts[$0 ..< $0 + 2]) == folders }.map { $0 + 2 }
    }

    /// `Dropbox` for `Dropbox-Personal` and `Dropbox (Personal)`, because the addition depends on how many accounts a device has.
    private static func provider(_ folder: String) -> String {
        String(folder.prefix { $0 != "-" && $0 != "(" }).trimmingCharacters(in: .whitespaces)
    }
}

/// Finds the saved queries that belong to an opened file.
public enum QueryMatch: Equatable, Sendable {
    case attached(UUID)
    /// One or more could belong to it, but only the user can know.
    case ask([UUID])
    case none

    private enum Columns { case same, similar, different }

    /// Attaches a collection only if it is the only one that fits.
    /// - Parameter chosen: what the user chose on this device for the file at this path. It can be a collection that has no queries yet.
    public init(_ file: FileClues, chosen: UUID? = nil, in all: [QueryCollection]) {
        let all = all.filter { !$0.queries.isEmpty }
        if let chosen {
            guard let collection = all.first(where: { $0.id == chosen }) else { self = .none; return }
            // Another file may be at this path now.
            self = Self.compare(file.columns, collection.file.columns) == .different ? .ask([chosen]) : .attached(chosen)
            return
        }
        func isHere(_ other: QueryCollection) -> Bool { other.file.places.contains(where: file.places.contains) }
        let here = all.filter { isHere($0) && Self.compare(file.columns, $0.file.columns) != .different }
        // Without a place that can be compared, the name and all columns have to be the same.
        let alike = all.filter { other in
            (file.places.isEmpty || other.file.places.isEmpty) && other.file.name == file.name && Self.compare(file.columns, other.file.columns) == .same
        }
        let fitting = here.isEmpty ? alike : here
        if fitting.count == 1 { self = .attached(fitting[0].id); return }
        let possible = fitting.isEmpty ? all.filter { other in
            switch Self.compare(file.columns, other.file.columns) {
            // Renamed or moved, or another file of the same kind.
            case .same: true
            case .similar: other.file.name == file.name
            case .different: isHere(other)
            }
        } : fitting
        self = possible.isEmpty ? .none : .ask(possible.map(\.id))
    }

    private static func compare(_ one: [String], _ other: [String]) -> Columns {
        let one = Set(one), other = Set(other)
        if one == other { return .same }
        return one.intersection(other).count * 2 >= max(one.count, other.count) ? .similar : .different
    }
}
