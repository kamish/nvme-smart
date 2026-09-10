import AppKit
import NVMeCore
import SwiftUI

/// Owns process presence and the collection lifecycle.
///
/// The bundle is `LSUIElement`, so the app is tray-first. When the tray icon is
/// switched off the activation policy flips to `.regular`, otherwise closing the
/// window would leave the app unreachable.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var defaultsObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        SettingsKey.registerDefaults()
        AppDelegate.applyActivationPolicy()

        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { AppDelegate.applyActivationPolicy() }
        }

        // First ever launch: show the window once, so the app is not invisible
        // to someone who just installed it. Later launches start in the tray.
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: SettingsKey.hasLaunchedBefore) {
            defaults.set(true, forKey: SettingsKey.hasLaunchedBefore)
            WindowManager.shared.showMain()
        }

        Task { @MainActor in
            await AppModel.shared.start()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared.collector?.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        NSApp.activate()
        if !hasVisibleWindows { WindowManager.shared.showMain() }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Tray on -> `.accessory` (no Dock icon). Tray off -> `.regular`, plus a
    /// visible window, so the UI is never unreachable.
    static func applyActivationPolicy() {
        let trayVisible = UserDefaults.standard.bool(forKey: SettingsKey.showMenuBarIcon)
        let wanted: NSApplication.ActivationPolicy = trayVisible ? .accessory : .regular
        guard NSApp.activationPolicy() != wanted else { return }
        NSApp.setActivationPolicy(wanted)
        if !trayVisible {
            WindowManager.shared.showMain()
        }
    }
}
