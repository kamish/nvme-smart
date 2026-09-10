import NVMeCore
import SwiftUI

@main
struct NVMeMonitorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @AppStorage(SettingsKey.showMenuBarIcon) private var showMenuBarIcon = true
    @State private var model = AppModel.shared

    /// The only scene is the menu bar extra; the main and settings windows are
    /// AppKit-hosted (see `WindowManager`) so every entry point can present them.
    var body: some Scene {
        MenuBarExtra(isInserted: $showMenuBarIcon) {
            MenuBarContent()
                .environment(model)
        } label: {
            MenuBarLabel()
                .environment(model)
        }
        .menuBarExtraStyle(.menu)
    }
}
