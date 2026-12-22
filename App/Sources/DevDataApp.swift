import DevStyleKit
import SwiftUI

@MainActor
enum AppStyle {
    static let store = DevStyleStore()
}

@main
struct DevDataApp: App {
    var body: some Scene {
        WindowGroup {
            ViewerScreen().devStyle(AppStyle.store, requested: nil)
        }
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
