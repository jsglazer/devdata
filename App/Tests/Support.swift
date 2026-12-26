@testable import DevData
import DevDataCore
import DevDataFiles
import Foundation

/// Gives the next prepared answer, and notes what was asked.
@MainActor
final class TestPrompts: EditorPrompts {
    var closing: ClosingAnswer = .cancel
    var conflict: ConflictAnswer = .cancel
    var chosenFolder: URL?
    var chosenName: String?
    private(set) var asked: [String] = []

    nonisolated init() {}
    func saveBeforeClosing(_: String) async -> ClosingAnswer { asked.append("closing"); return closing }
    func versionToKeep(_: String, isMissing: Bool) async -> ConflictAnswer { asked.append(isMissing ? "missing" : "changed"); return conflict }
    func folder(for file: URL) async -> URL? { asked.append("folder of \(file.lastPathComponent)"); return chosenFolder }
    func columnName() async -> String? { asked.append("column name"); return chosenName }
}

extension FileEditor {
    /// An editor without a file on disk.
    convenience init(testing file: DataFile) {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        self.init(
            EditSession(file), onDisk: file.bytes, access: FileAccess(folder.appending(path: "none.csv")), isRecovered: false,
            surroundings: .init(storage: AppFolders(folder), now: { Date(timeIntervalSince1970: 0) }), prompts: TestPrompts(),
        )
    }
}
