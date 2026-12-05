import AppKit
import CleanMacKit
import CleanUI
import SwiftUI
import UserNotifications

struct CleanAnalogApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("CleanAnalog", id: "main") {
            RootView()
                .environment(model)
                .preferredColorScheme(model.settings.theme.colorScheme)
                .frame(minWidth: Metrics.windowMinimum.width, minHeight: Metrics.windowMinimum.height)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: Metrics.windowDefault.width, height: Metrics.windowDefault.height)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Scan") {
                Button("Smart Scan") { model.selection = .overview; model.smartScan.start(app: model) }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
            }
        }

        MenuBarExtra(isInserted: Binding(
            get: { model.settings.showMenuBarIcon },
            set: { model.settings.showMenuBarIcon = $0 }
        )) {
            MenuBarView()
                .environment(model)
                .environment(model.menuBarDetails)
                .preferredColorScheme(model.settings.theme.colorScheme)
        } label: {
            MenuBarLabel().environment(model)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private let dockPresence = DockPresence()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Built as a plain SwiftPM executable, so make sure we behave like a regular app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // Hide the Dock icon when the window closes; the app stays in the menu bar.
        dockPresence.start()
        // The Dock icon chosen in Settings, light or dark to match the system.
        AppIconController.shared.start()
        // WP11: show alert banners while the app is in front, and open the right screen on click.
        if SystemNotifications.isAvailable { UNUserNotificationCenter.current().delegate = self }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let screen = response.notification.request.content.userInfo[SystemNotifications.screenKey] as? String
        await MainActor.run {
            NotificationCenter.default.post(name: .openScreenRequest, object: nil, userInfo: screen.map { ["screen": $0] })
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
