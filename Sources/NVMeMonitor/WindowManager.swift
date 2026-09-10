import AppKit
import NVMeCore
import SwiftUI

/// Owns the app's windows.
///
/// The main window and settings window are plain `NSWindow`s hosting SwiftUI
/// views rather than SwiftUI `Window`/`Settings` scenes: in this `LSUIElement`
/// app a scene cannot be presented from AppKit (Dock reopen, the menu bar
/// toggle, launch with the tray disabled) - SwiftUI keeps an off-screen
/// placeholder until it decides to realize the scene, so those entry points
/// would silently do nothing. Hosting the views directly makes every entry
/// point deterministic.
@MainActor
final class WindowManager {
    static let shared = WindowManager()

    private var mainWindow: NSWindow?
    private var settingsWindow: NSWindow?

    func showMain() {
        if let mainWindow {
            present(mainWindow)
            return
        }
        let window = makeWindow(
            WindowSpec(
                title: "NVMe Monitor",
                identifier: "main",
                autosaveName: "NVMeMonitorMainV2",
                size: WindowManager.defaultMainContentSize(),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                closesOnEscape: true
            ),
            content: RootView().environment(AppModel.shared)
        )
        window.contentMinSize = NSSize(width: 820, height: 560)
        mainWindow = window
        present(window)
    }

    func closeMain() {
        mainWindow?.performClose(nil)
    }

    func showSettings() {
        if let settingsWindow {
            present(settingsWindow)
            return
        }
        let window = makeWindow(
            WindowSpec(
                title: "NVMe Monitor Settings",
                identifier: "settings",
                autosaveName: "NVMeMonitorSettings",
                size: CGSize(width: 560, height: 640),
                styleMask: [.titled, .closable]
            ),
            content: SettingsView().environment(AppModel.shared)
        )
        settingsWindow = window
        present(window)
    }

    private func present(_ window: NSWindow) {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Opens wide and tall enough for the whole sidebar plus a chart column, but
    /// never larger than the screen it opens on.
    private static func defaultMainContentSize() -> CGSize {
        let visible = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1280, height: 880)
        return CGSize(
            width: min(1280, visible.width - 40),
            height: min(880, visible.height - 80) // 80 = titlebar + toolbar + margin
        )
    }

    private struct WindowSpec {
        let title: String
        let identifier: String
        let autosaveName: String
        let size: CGSize
        let styleMask: NSWindow.StyleMask
        /// Closes on Escape, matching the standard macOS panel-dismiss
        /// convention. `cancelOperation(_:)` is the responder-chain fallback
        /// for Escape, so this fires regardless of which SwiftUI subview
        /// (e.g. the sidebar list) currently holds first responder.
        var closesOnEscape: Bool = false
    }

    private func makeWindow<Content: View>(_ spec: WindowSpec, content: Content) -> NSWindow {
        let window = spec.closesOnEscape
            ? EscapeClosableWindow(
                contentRect: NSRect(origin: .zero, size: spec.size),
                styleMask: spec.styleMask,
                backing: .buffered,
                defer: false
            )
            : NSWindow(
                contentRect: NSRect(origin: .zero, size: spec.size),
                styleMask: spec.styleMask,
                backing: .buffered,
                defer: false
            )
        window.title = spec.title
        window.identifier = NSUserInterfaceItemIdentifier(spec.identifier)
        window.contentView = NSHostingView(rootView: content)
        window.isReleasedWhenClosed = false
        window.center()
        // `setFrameAutosaveName` only saves; the stored frame has to be applied
        // explicitly, otherwise a user resize is lost on the next launch.
        window.setFrameAutosaveName(spec.autosaveName)
        _ = window.setFrameUsingName(spec.autosaveName)
        return window
    }
}

/// A plain window whose Escape key closes it.
///
/// `cancelOperation(_:)` is the AppKit action Escape resolves to when no
/// first responder along the chain claims it first (e.g. a text field
/// cancelling an in-progress edit) - overriding it here is the standard,
/// responder-chain-correct way to make Escape dismiss a window regardless of
/// which SwiftUI subview currently holds first responder.
private final class EscapeClosableWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        performClose(sender)
    }
}
