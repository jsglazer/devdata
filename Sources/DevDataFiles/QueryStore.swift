import DevDataCore
import Foundation

/// The versions that iCloud keeps when two devices have changed the same file.
public protocol ConflictVersions: Sendable {
    /// The content of each, and where it is.
    func versions(of file: URL) throws -> [URL: Data]
    /// Called when everything in these versions is in the file itself.
    func remove(_ versions: [URL], of file: URL) throws
}

/// All saved queries: one small file for each data file, kept on this device and in DevData's iCloud folder.
///
/// The copy on this device is written first and always works. `sync` then brings both together. For that it remembers what iCloud held the last time, so it
/// knows on which side something was changed. A file that is missing in iCloud is written there again: nothing is ever deleted because it was not found.
public actor QueryStore {
    public enum Cloud: Equatable, Sendable {
        case current
        /// Signed out, or iCloud Drive is off for DevData.
        case unavailable
        case failed(String)
    }

    private let local: URL
    /// What iCloud held after the last sync.
    private var base: URL { local.appending(path: "In iCloud") }
    private let cloud: @Sendable () -> URL?
    private let conflicts: any ConflictVersions

    /// - Parameter cloud: the folder in iCloud, or nil if there is none now. The answer can take a while, so it is never asked on the main thread.
    public init(local: URL, cloud: @escaping @Sendable () -> URL?, conflicts: any ConflictVersions = SystemConflictVersions()) {
        self.local = local
        self.cloud = cloud
        self.conflicts = conflicts
    }

    // MARK: On this device

    /// All collections that can be read, and what is wrong with the others.
    public func collections() throws -> (all: [QueryCollection], problems: [String]) {
        var all: [QueryCollection] = [], problems: [String] = []
        for id in try Self.ids(in: local) {
            do { if let collection = try read(id, in: local) { all.append(collection) } } catch { problems.append(error.userMessage) }
        }
        return (all.sorted { $0.id.uuidString < $1.id.uuidString }, problems)
    }

    /// Changes one collection, starting from what is kept now.
    @discardableResult
    public func update(_ id: UUID, _ change: @Sendable (QueryCollection?) throws -> QueryCollection) throws -> QueryCollection {
        let old = try read(id, in: local), new = try change(old)
        if new != old { try write(new, in: local) }
        return new
    }

    private func read(_ id: UUID, in folder: URL) throws -> QueryCollection? {
        do { return try Self.decode(Data(contentsOf: Self.url(id, in: folder)), id) } catch let error as NSError where error.isMissingFile { return nil }
    }

    private func write(_ collection: QueryCollection, in folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.encode(collection).write(to: Self.url(collection.id, in: folder), options: .atomic)
    }

    // MARK: With iCloud

    /// Takes over what other devices have changed, and passes on what was changed here.
    public func sync() -> Cloud {
        guard let folder = cloud() else { return .unavailable }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var problems: [String] = []
            for id in try Set(Self.ids(in: folder)).union(Self.ids(in: local)).sorted(by: { $0.uuidString < $1.uuidString }) {
                do { try sync(id, with: folder) } catch { problems.append(error.userMessage) }
            }
            return problems.isEmpty ? .current : .failed(problems.joined(separator: "\n"))
        } catch { return .failed(error.userMessage) }
    }

    private func sync(_ id: UUID, with folder: URL) throws {
        let file = Self.url(id, in: folder), theirs = try CloudFile.read(file), versions = try conflicts.versions(of: file)
        // A collection that cannot be read, on either side, ends this here. So it is not written over.
        let mine = try read(id, in: local), old = try read(id, in: base)
        let inCloud = try theirs.map { try Self.decode($0, id) }
        let known = [mine, inCloud].compactMap(\.self)
        var others = try versions.sorted { $0.key.path < $1.key.path }.map { try Self.decode($0.value, id) }
        guard var result = known.last ?? others.popLast() else { return }
        if known.count == 2 { result = .merged(known[0], known[1], base: old) }
        // Another device wrote these without having seen what iCloud holds.
        for other in others { result = .merged(result, other, base: old, countsDeletions: false) }
        if result != mine { try write(result, in: local) }
        if result != inCloud { try CloudFile.write(Self.encode(result), to: file, over: theirs) }
        if !versions.isEmpty { try conflicts.remove(Array(versions.keys), of: file) }
        if result != old { try write(result, in: base) }
    }

    // MARK: The files

    private struct Problem: UserProblem { let message: String }
    private struct Header: Decodable { let format: Int }

    private static func url(_ id: UUID, in folder: URL) -> URL { folder.appending(path: id.uuidString + ".json") }

    private static func ids(in folder: URL) throws -> [UUID] {
        do {
            return try FileManager.default.contentsOfDirectory(atPath: folder.path).compactMap { name in
                // iCloud calls a file that is not on this device yet `.name.icloud`.
                let isWaiting = name.hasPrefix(".") && name.hasSuffix(".icloud"), name = isWaiting ? String(name.dropFirst().dropLast(7)) : name
                return name.hasSuffix(".json") ? UUID(uuidString: String(name.dropLast(5))) : nil
            }
        } catch let error as NSError where error.isMissingFile { return [] }
    }

    /// These are DevData's own files. The user's data files never go through a decoder.
    private static func decode(_ data: Data, _ id: UUID) throws -> QueryCollection {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let format = try? decoder.decode(Header.self, from: data).format else { throw Problem(message: "A file with saved queries is damaged: \(id).") }
        guard format <= QueryCollection.currentFormat else { throw Problem(message: "Some saved queries were made by a newer version of DevData.") }
        do {
            let collection = try decoder.decode(QueryCollection.self, from: data)
            guard collection.id == id else { throw CocoaError(.coderInvalidValue) }
            return collection
        } catch { throw Problem(message: "A file with saved queries is damaged: \(id).") }
    }

    private static func encode(_ collection: QueryCollection) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(collection)
    }
}

/// Coordinated reading and writing in the iCloud folder. Gives up if iCloud does not answer, for example without a network.
private enum CloudFile {
    static let patience = 15.0

    private struct Changed: UserProblem { let message = "Saved queries were changed in iCloud at the same moment. DevData will try again." }

    static func read(_ url: URL) throws -> Data? {
        let waiting = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).icloud")
        if FileManager.default.fileExists(atPath: waiting.path) { try FileManager.default.startDownloadingUbiquitousItem(at: url) }
        do {
            return try coordinated { coordinator, problem, result in
                coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: problem) { url in result(Result { try contents(url) }) }
            }
        } catch let error as NSError where error.isMissingFile { return nil }
    }

    /// - Parameter old: what must still be there, or nil for no file.
    static func write(_ data: Data, to url: URL, over old: Data?) throws {
        try coordinated { coordinator, problem, result in
            coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: problem) { url in
                result(Result {
                    guard try contents(url) == old else { throw Changed() }
                    try data.write(to: url, options: .atomic)
                })
            }
        }
    }

    private static func contents(_ url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) } catch let error as NSError where error.isMissingFile { return nil }
    }

    private static func coordinated<Output>(
        _ body: (NSFileCoordinator, NSErrorPointer, (Result<Output, any Error>) -> Void) -> Void,
    ) throws -> Output {
        // `cancel` is made to be called from another thread.
        nonisolated(unsafe) let coordinator = NSFileCoordinator()
        let giveUp = DispatchWorkItem { coordinator.cancel() }
        DispatchQueue.global().asyncAfter(deadline: .now() + patience, execute: giveUp)
        defer { giveUp.cancel() }
        var problem: NSError?, result: Result<Output, any Error> = .failure(CocoaError(.ubiquitousFileUnavailable))
        body(coordinator, &problem) { result = $0 }
        if let problem { throw problem }
        return try result.get()
    }
}

public struct SystemConflictVersions: ConflictVersions {
    public init() {}

    public func versions(of file: URL) throws -> [URL: Data] {
        try Dictionary(uniqueKeysWithValues: (NSFileVersion.unresolvedConflictVersionsOfItem(at: file) ?? []).map { try ($0.url, Data(contentsOf: $0.url)) })
    }

    /// Only the ones that were read. Another one may have arrived since.
    public func remove(_ versions: [URL], of file: URL) throws {
        for version in NSFileVersion.unresolvedConflictVersionsOfItem(at: file) ?? [] where versions.contains(version.url) {
            version.isResolved = true
            try version.remove()
        }
    }
}

public extension QueryStore {
    /// DevData's own folder in iCloud. Nil without iCloud.
    static let iCloudFolder: @Sendable () -> URL? = {
        // Quick, and nil if nobody is signed in.
        guard FileManager.default.ubiquityIdentityToken != nil else { return nil }
        return FileManager.default.url(forUbiquityContainerIdentifier: "iCloud.com.jsglazer.devdata")?.appending(path: "Saved Queries")
    }
}
