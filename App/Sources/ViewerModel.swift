import DevDataCore
import DevDataDrawings
import DevDataFiles
import DevDataSamples
import Foundation
import Observation

/// Opens files in the background and holds the one that is shown. Milestone 1 shows files and never writes to them.
@MainActor @Observable
final class ViewerModel {
    struct Opened: Sendable {
        let name: String
        let file: DataFile
        let seconds: Double
        /// Memory of the whole app after opening, and the most it used.
        let memory: (now: Int, peak: Int)?
    }

    enum State: Sendable {
        case empty
        case loading(String)
        case shown(Opened)
        case drawing(name: String, DrawingData)
        case choosingEncoding(URL, [TextEncoding])
        case failed(String)
    }

    private(set) var state = State.empty
    private var work: Task<State, any Error>?

    func open(_ url: URL, encoding: TextEncoding? = nil) {
        start("Opening \(url.lastPathComponent)…", url: url) { try Self.load(url, encoding: encoding) }
    }

    /// Makes the 1-million-row test file and opens it like any other file.
    func openSample(_ format: SampleFile.Format, rows: Int = 1_000_000) {
        let url = FileManager.default.temporaryDirectory.appending(path: format == .csv ? "Test.csv" : "Test.json")
        start("Making a test file of \(rows.formatted()) rows…", url: url) {
            try Data().write(to: url)
            let handle = try FileHandle(forWritingTo: url)
            try SampleFile(format, rows: rows).write { piece in
                try Task.checkCancellation()
                try autoreleasepool { try handle.write(contentsOf: piece) }
            }
            try handle.close()
            return try Self.load(url, encoding: nil)
        }
    }

    func cancel() { work?.cancel() }

    private func start(_ message: String, url: URL, _ body: @escaping @Sendable () throws -> State) {
        work?.cancel()
        state = .loading(message)
        let task = Task.detached(priority: .userInitiated) { try body() }
        work = task
        Task {
            let result = await task.result
            guard work == task else { return } // another file was opened meanwhile
            work = nil
            switch result {
            case let .success(loaded): state = loaded
            case .failure(is CancellationError): state = .empty
            case let .failure(OpenProblem.encodingUnclear(candidates)): state = .choosingEncoding(url, candidates)
            case let .failure(problem as OpenProblem): state = .failed(problem.message)
            case let .failure(error): state = .failed(error.localizedDescription)
            }
        }
    }

    private nonisolated static func load(_ url: URL, encoding: TextEncoding?) throws -> State {
        let name = url.lastPathComponent
        let kind = DataFile.Kind(fileName: name)
        guard kind != nil || DrawingData.isDrawing(fileName: name) else {
            throw OpenProblem.unsupported("DevData opens CSV, JSON and JSONC files, and DevDraw drawings.")
        }
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        let start = ContinuousClock.now
        guard let bytes = try DiskFile(url).contents(memory: SystemMemory.memoryGuard) else { throw CocoaError(.fileReadNoSuchFile) }
        guard let kind else { return try .drawing(name: name, DrawingData(bytes: bytes)) }
        let file = try DataFile(bytes: bytes, options: .init(kind: kind, encoding: encoding), memory: SystemMemory.memoryGuard)
        let time = (ContinuousClock.now - start).components
        return .shown(Opened(
            name: name, file: file, seconds: Double(time.seconds) + Double(time.attoseconds) / 1e18, memory: SystemMemory.used(),
        ))
    }
}
