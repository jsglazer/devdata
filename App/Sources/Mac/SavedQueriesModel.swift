#if os(macOS)
    import DevDataCore
    import DevDataFiles
    import Foundation
    import Observation

    /// The saved queries of one open file.
    @MainActor @Observable
    final class SavedQueriesModel {
        /// Those of every file.
        private(set) var all: [QueryCollection] = []
        private(set) var match = QueryMatch.none
        private(set) var problem: String?
        /// Whether other devices get the queries. Nil until that is known.
        private(set) var cloud: QueryStore.Cloud?

        @ObservationIgnored private let file: URL
        @ObservationIgnored private let clues: FileClues
        @ObservationIgnored private let surroundings: EditorSurroundings
        private var store: QueryStore { surroundings.queries }

        init(_ file: URL, columns: [String], surroundings: EditorSurroundings) {
            self.file = file
            self.surroundings = surroundings
            clues = FileClues(path: file.resolvingSymlinksInPath().path, columns: columns)
        }

        var attached: QueryCollection? { if case let .attached(id) = match { all.first { $0.id == id } } else { nil } }
        var queries: [SavedQuery] { attached?.queries ?? [] }
        /// Collections that may belong to this file.
        var candidates: [QueryCollection] { if case let .ask(ids) = match { all.filter { ids.contains($0.id) } } else { [] } }
        /// Those of other files, for choosing them by hand.
        var others: [QueryCollection] { all.filter { $0.id != attached?.id && !$0.queries.isEmpty } }

        /// First what is on this device, and then what iCloud has.
        func load() async {
            problem = nil
            await read()
            await sync()
        }

        private func sync() async {
            let result = await store.sync()
            cloud = result
            await read()
            if case let .failed(message) = result { problem = "Saved queries were not brought together with iCloud. They are kept on this Mac. \(message)" }
        }

        private func read() async {
            do {
                let (all, problems) = try await store.collections()
                self.all = all
                match = try QueryMatch(clues, chosen: surroundings.storage.settings(of: file).queries, in: all)
                if let first = problems.first { problem = first }
            } catch { problem = error.userMessage }
        }

        // MARK: Changes

        /// Saves a statement under a name. A query of this file with the same name is replaced.
        func save(_ sql: String, as name: String) async {
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines), now = surroundings.now()
            guard !name.isEmpty else { return }
            await perform {
                // Whatever may belong to the file and was not chosen belongs to another one.
                let id = if let known = attached?.id { known } else { try await startNew() }
                try await store.update(id) { [clues] old in
                    var new = old ?? QueryCollection(id: id, file: clues, fileChanged: now)
                    new.note(clues, at: now)
                    new.set(SavedQuery(id: new.query(named: name)?.id ?? UUID(), name: name, sql: sql, changed: now))
                    return new
                }
                try remember(id)
            }
        }

        /// Returns false if another query has this name.
        func rename(_ query: SavedQuery, to name: String) async -> Bool {
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines), now = surroundings.now()
            guard !name.isEmpty, name != query.name else { return true }
            guard !queries.contains(where: { $0.name == name }) else { return false }
            await change { $0.set(SavedQuery(id: query.id, name: name, sql: $0.query(named: query.name)?.sql ?? query.sql, changed: now)) }
            return true
        }

        func delete(_ query: SavedQuery) async { await change { $0.remove(query.id) } }

        private func change(_ body: @escaping @Sendable (inout QueryCollection) -> Void) async {
            guard let id = attached?.id else { return }
            await perform {
                try await store.update(id) { old in
                    guard var new = old else { throw CocoaError(.fileReadNoSuchFile) }
                    body(&new)
                    return new
                }
            }
        }

        // MARK: Which queries belong to the file

        /// The user has chosen a collection. From now on it is found by the place of this file as well, on every device.
        func attach(_ id: UUID) async {
            let now = surroundings.now()
            await perform {
                try await leavePlace(except: id)
                try await store.update(id) { [clues] old in
                    guard var new = old else { throw CocoaError(.fileReadNoSuchFile) }
                    new.note(clues, at: now)
                    return new
                }
                try remember(id)
            }
        }

        /// None of the known collections belongs to the file.
        func attachNone() async { await perform { _ = try await startNew() } }

        private func startNew() async throws -> UUID {
            if let chosen = try surroundings.storage.settings(of: file).queries, match == .none { return chosen }
            let id = UUID()
            try await leavePlace(except: id)
            try remember(id)
            return id
        }

        /// A place belongs to one collection.
        private func leavePlace(except id: UUID) async throws {
            let now = surroundings.now()
            for other in all where other.id != id && other.file.places.contains(where: clues.places.contains) {
                try await store.update(other.id) { [clues] old in
                    guard var new = old else { return other }
                    new.forget(places: clues.places, at: now)
                    return new
                }
            }
        }

        private func remember(_ id: UUID) throws {
            var settings = try surroundings.storage.settings(of: file)
            settings.queries = id
            try surroundings.storage.keep(settings, of: file)
        }

        private func perform(_ body: () async throws -> Void) async {
            problem = nil
            do { try await body() } catch { problem = "The saved queries were not changed. \(error.userMessage)" }
            await read()
            let found = problem
            await sync()
            problem = found ?? problem
        }
    }
#endif
