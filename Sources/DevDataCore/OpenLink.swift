import Foundation

/// A `devdata:` link, as DevDraw's Edit in DevData button sends it. It can only name a file to open. See `Docs/LINKS.md`.
public struct OpenLink: Equatable, Sendable {
    public static let scheme = "devdata"

    public enum Problem: UserProblem, Equatable {
        case unknown, noFile

        public var message: String {
            switch self {
            case .unknown: "DevData does not know this link. The only kind there is opens a file: devdata://open?file=…"
            case .noFile: "This link does not say which file to open. It needs one complete path."
            }
        }
    }

    /// Complete, without `..`.
    public let path: String

    public static func isLink(_ url: URL) -> Bool { url.scheme?.lowercased() == scheme }

    public init(_ url: URL) throws(Problem) {
        guard Self.isLink(url), let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.host?.lowercased() == "open",
              parts.path.isEmpty || parts.path == "/" else { throw .unknown }
        let files = (parts.queryItems ?? []).filter { $0.name == "file" }.compactMap(\.value)
        guard files.count == 1, files[0].hasPrefix("/"), !files[0].unicodeScalars.contains("\0") else { throw .noFile }
        var folders: [Substring] = []
        for part in files[0].split(separator: "/") where part != "." {
            if part == ".." { _ = folders.popLast() } else { folders.append(part) }
        }
        guard !folders.isEmpty else { throw .noFile }
        path = "/" + folders.joined(separator: "/")
    }
}
