import SwiftUI

/// Shown instead of a file whose changes were not saved the last time.
struct UnsavedChangesView: View {
    let model: ViewerModel
    let url: URL

    var body: some View {
        VStack(spacing: 12) {
            Text("DevData closed before your changes to “\(url.lastPathComponent)” were saved.")
            Button("Restore My Changes") { model.continueUnsavedChanges(of: url) }.keyboardShortcut(.defaultAction)
            Button("Discard My Changes", role: .destructive) { model.discardUnsavedChanges(of: url) }
        }
        .padding()
    }
}
