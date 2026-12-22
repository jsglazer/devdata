import DevDataCore
import Foundation

/// A data file on the real disk. All access is coordinated with other programs, so Dropbox and iCloud finish their own work first.
/// `NewVersion.replaceOriginal` is the only place in DevData that replaces a user's file.
public struct DiskFile: DataFileAccess {
    private let url: URL

    /// A link is followed, so that saving replaces the file it points to and not the link.
    public init(_ url: URL) { self.url = url.resolvingSymlinksInPath() }

    public var name: String { url.lastPathComponent }

    public func contents() throws -> [UInt8]? { try contents(memory: .unlimited) }

    /// Refuses before reading if the file alone would not fit in memory.
    public func contents(memory: MemoryGuard) throws -> [UInt8]? {
        var coordinationError: NSError?
        var result: Result<[UInt8]?, any Error> = .success(nil)
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { url in
            result = Result { try RawFile.read(url, memory: memory) }
        }
        if let coordinationError {
            if coordinationError.isMissingFile { return nil }
            throw coordinationError
        }
        return try result.get()
    }

    public func compare(with expected: [UInt8]) throws -> DiskState { try RawFile.compare(url, with: expected) }

    public func stage(_ bytes: [UInt8]) throws -> any StagedFile {
        // Replacing a file needs access to its folder only, so a locked file has to be refused here.
        if FileManager.default.fileExists(atPath: url.path), !FileManager.default.isWritableFile(atPath: url.path) {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: url.path])
        }
        let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        let new = NewVersion(folder: folder, original: url)
        do { try RawFile.create(new.url, bytes: bytes) } catch { new.discard(); throw error }
        return new
    }

    private struct NewVersion: StagedFile {
        let folder: URL
        let original: URL
        var url: URL { folder.appending(path: original.lastPathComponent) }

        func holds(_ bytes: [UInt8]) throws -> Bool { try RawFile.compare(url, with: bytes) == .same }

        func replaceOriginal(check: () throws -> Void) throws {
            var coordinationError: NSError?
            var result: Result<Void, any Error> = .success(())
            NSFileCoordinator().coordinate(writingItemAt: original, options: [], error: &coordinationError) { original in
                result = Result {
                    try check()
                    if FileManager.default.fileExists(atPath: original.path) {
                        _ = try FileManager.default.replaceItemAt(original, withItemAt: url)
                    } else {
                        try FileManager.default.moveItem(at: url, to: original)
                    }
                }
            }
            if let coordinationError { throw coordinationError }
            try result.get()
        }

        /// Only removes the temporary folder. A folder that stays behind does no harm and is removed by the system.
        func discard() { try? FileManager.default.removeItem(at: folder) }
    }
}

/// Uncoordinated reading and writing of whole files.
enum RawFile {
    private static let chunk = 1 << 20

    /// Nil if there is no file.
    static func read(_ url: URL, memory: MemoryGuard) throws -> [UInt8]? {
        guard let handle = try open(url) else { return nil }
        defer { try? handle.close() }
        let size = try Int(handle.seekToEnd())
        try handle.seek(toOffset: 0)
        // The file itself, and at least a third more for the positions of its values.
        try memory.require(size + size / 3)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(size)
        try forEachChunk(of: handle) { data in
            try Task.checkCancellation()
            bytes += data
            return true
        }
        return bytes
    }

    static func compare(_ url: URL, with expected: [UInt8]) throws -> DiskState {
        guard let handle = try open(url) else { return .missing }
        defer { try? handle.close() }
        var position = 0, isSame = true
        try forEachChunk(of: handle) { data in
            isSame = position + data.count <= expected.count && data.elementsEqual(expected[position ..< position + data.count])
            position += data.count
            return isSame
        }
        return isSame && position == expected.count ? .same : .changed
    }

    /// Reads to the end, or until the body returns false. Frees each piece at once instead of when the caller returns.
    private static func forEachChunk(of handle: FileHandle, _ body: (Data) throws -> Bool) throws {
        while try autoreleasepool(invoking: {
            guard let data = try handle.read(upToCount: chunk), !data.isEmpty else { return false }
            return try body(data)
        }) {}
    }

    /// Creates a new file and waits until it is really on the disk. Never replaces a file.
    static func create(_ url: URL, bytes: [UInt8]) throws {
        try Data().write(to: url, options: .withoutOverwriting)
        let handle = try FileHandle(forWritingTo: url)
        do {
            for start in stride(from: 0, to: bytes.count, by: chunk) {
                try autoreleasepool { try handle.write(contentsOf: Data(bytes[start ..< min(start + chunk, bytes.count)])) }
            }
            // An ordinary sync leaves the data in the drive's own memory, where a power cut can lose it. Some network drives offer nothing better.
            if fcntl(handle.fileDescriptor, F_FULLFSYNC) != 0 { try handle.synchronize() }
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
    }

    private static func open(_ url: URL) throws -> FileHandle? {
        do {
            return try FileHandle(forReadingFrom: url)
        } catch let error as NSError where error.isMissingFile {
            return nil
        }
    }
}

extension NSError {
    var isMissingFile: Bool {
        domain == NSCocoaErrorDomain && (code == CocoaError.fileReadNoSuchFile.rawValue || code == CocoaError.fileNoSuchFile.rawValue)
    }
}
