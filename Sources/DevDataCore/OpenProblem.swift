/// Why a file cannot be opened. Nothing is ever repaired or guessed: the user gets the reason and, where there is one, the line.
public enum OpenProblem: Error, Equatable, Sendable {
    case malformed(line: Int, reason: String)
    /// The bytes fit more than one encoding. The user has to choose one of these.
    case encodingUnclear([TextEncoding])
    case empty
    case unsupported(String)
    case tooLarge(bytes: Int)
    case notEnoughMemory(needed: Int, available: Int)

    public var message: String {
        switch self {
        case let .malformed(line, reason): "Line \(line): \(reason)"
        case .encodingUnclear: "The text encoding of this file is unclear. Choose the one that shows its text correctly."
        case .empty: "The file is empty."
        case let .unsupported(reason): reason
        case let .tooLarge(bytes): "The file is too large to open (\(bytes / 1_000_000) MB)."
        case let .notEnoughMemory(needed, available):
            "This device does not have enough free memory to open the file. It needs about \(needed / 1_000_000) MB and \(available / 1_000_000) MB is free."
        }
    }
}

/// Watches free memory while a file loads, so the app can refuse before the system ends it.
public struct MemoryGuard: Sendable {
    /// Always left free for the rest of the app.
    public static let reserve = 100_000_000

    /// Free memory in bytes, or nil if it is not known.
    private let available: @Sendable () -> Int?

    public init(available: @escaping @Sendable () -> Int?) { self.available = available }

    public static let unlimited = MemoryGuard { nil }

    public func require(_ bytes: Int) throws {
        guard let free = available(), free < bytes + Self.reserve else { return }
        throw OpenProblem.notEnoughMemory(needed: bytes + Self.reserve, available: free)
    }

    /// Called at regular steps of every long loop: stops when the user cancels or memory runs low.
    package func checkpoint() throws {
        try Task.checkCancellation()
        guard let free = available(), free < Self.reserve / 2 else { return }
        throw OpenProblem.notEnoughMemory(needed: Self.reserve / 2, available: free)
    }
}
