import DevStyleKit
import SwiftUI

@MainActor
enum AppStyle {
    static let store = DevStyleStore()
}

@main
struct DevDataApp: App {
    #if os(macOS)
        @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
        @Environment(\.openWindow) private var openWindow
    #endif

    var body: some Scene {
        #if os(macOS)
            // The app delegate gets files from the Finder, but only SwiftUI can make a window.
            // swiftlint:disable:next redundant_discardable_let
            let _ = IncomingFiles.shared.makeWindow = { [openWindow] in openWindow(id: ViewerScreen.windowID) }
        #endif
        WindowGroup(id: ViewerScreen.windowID) {
            ViewerScreen().devStyle(AppStyle.store, requested: nil)
            #if os(iOS)
                .task { EditorSurroundings.app.removeOldBackups() }
            #endif
        }
        #if os(macOS)
        .commands { EditorCommands() }
        #endif
        #if os(macOS)
            Settings {
                Form { DSStyleSettingsSection(store: AppStyle.store, appName: "DevData") }
                    .formStyle(.grouped)
                    .frame(width: 460)
                    .devStyle(AppStyle.store, requested: nil)
            }
        #endif
    }
}
