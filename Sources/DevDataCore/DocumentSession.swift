import Foundation

/// New content for a file, made from its original bytes.
public protocol SavableContent: Sendable {
    /// The whole new content, checked.
    func newBytes(memory: MemoryGuard) throws -> [UInt8]
}

/// The changes to one opened file: what is saved of them, and what has to be kept for after a crash.
public protocol DocumentSession: Sendable {
    associatedtype Snapshot: SavableContent
    associatedtype Record: Codable & Sendable

    var isDirty: Bool { get }
    /// Marks one moment, for a save that finishes later.
    var snapshot: Snapshot { get }
    mutating func markSaved(_ snapshot: Snapshot)

    /// The content the changes were made in.
    var originalBytes: [UInt8] { get }
    /// What has to be kept beside those bytes.
    var record: Record { get }
    init(bytes: [UInt8], record: Record, memory: MemoryGuard) throws
    /// What the disk held after the last save, or when the file was opened.
    func savedBytes(memory: MemoryGuard) throws -> [UInt8]
}

extension EditedFile: SavableContent {
    public func newBytes(memory: MemoryGuard) throws -> [UInt8] { try composed(memory: memory).bytes }
}

extension EditSession.Snapshot: SavableContent {
    public func newBytes(memory: MemoryGuard) throws -> [UInt8] { try file.newBytes(memory: memory) }
}

extension EditSession: DocumentSession {
    public var originalBytes: [UInt8] { current.original.bytes }
}

/// An error with a message for the user.
public protocol UserProblem: Error {
    var message: String { get }
}

public extension Error {
    var userMessage: String { (self as? any UserProblem)?.message ?? localizedDescription }
}

extension OpenProblem: UserProblem {}
extension EditProblem: UserProblem {}
extension SaveProblem: UserProblem {}
extension FilterProblem: UserProblem {}
