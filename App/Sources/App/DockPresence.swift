import AppKit

/// Dock behavior of a menu bar utility: the Dock icon is shown only while a main window is open.
/// Closing the last main window switches the app to `.accessory` (no Dock icon, no app menu),
/// and the app keeps running in the menu bar. Opening a main window again, for example from the
/// menu bar popover, switches back to `.regular` so the Dock icon and the app menu return.
/// With the menu bar icon turned off the app keeps its Dock icon, otherwise it would be unreachable.
@MainActor
final class DockPresence: NSObject {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init()
    }

    func start() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(windowDidBecomeKey(_:)), name: NSWindow.didBecomeKeyNotification, object: nil)
        center.addObserver(self, selector: #selector(windowWillClose(_:)), name: NSWindow.willCloseNotification, object: nil)
    }

    /// Same key and default as `AppSettings.showMenuBarIcon`.
    private var menuBarIconShown: Bool {
        defaults.object(forKey: "showMenuBarIcon") as? Bool ?? true
    }

    /// Main windows are the app's titled document-like windows. The MenuBarExtra popover, open
    /// and save panels, alerts and sheets are panels or child windows and do not count.
    private static func isMainWindow(_ window: NSWindow) -> Bool {
        !(window is NSPanel)
            && window.styleMask.contains(.titled)
            && window.level == .normal
            && window.sheetParent == nil
    }

    @objc private func windowDidBecomeKey(_ note: Notification) {
        guard let window = note.object as? NSWindow, Self.isMainWindow(window) else { return }
        showInDock()
    }

    @objc private func windowWillClose(_ note: Notification) {
        guard let closing = note.object as? NSWindow, Self.isMainWindow(closing) else { return }
        // Check on the next turn of the run loop, once the window is really gone.
        DispatchQueue.main.async { [weak self, weak closing] in
            self?.hideFromDockIfNoWindows(except: closing)
        }
    }

    private func showInDock() {
        guard NSApp.activationPolicy() != .regular else { return }
        NSApp.setActivationPolicy(.regular)
        // The Dock tile starts from the bundle icon again; put the chosen one back.
        AppIconController.shared.apply()
        // Re-activating makes the app menu appear right away after the policy switch.
        NSApp.activate(ignoringOtherApps: true)
    }

    private func hideFromDockIfNoWindows(except closing: NSWindow?) {
        guard menuBarIconShown, NSApp.activationPolicy() == .regular else { return }
        let stillOpen = NSApp.windows.contains { window in
            window !== closing && Self.isMainWindow(window) && (window.isVisible || window.isMiniaturized)
        }
        guard !stillOpen else { return }
        NSApp.setActivationPolicy(.accessory)
    }
}
