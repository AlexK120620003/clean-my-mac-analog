import AppKit
import CleanUI
import SwiftUI

@main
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
                Button("Smart Scan") { model.selection = .overview; model.junk.startScan(settings: model.settings) }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
            }
        }

        MenuBarExtra(isInserted: Binding(
            get: { model.settings.showMenuBarIcon },
            set: { model.settings.showMenuBarIcon = $0 }
        )) {
            MenuBarView()
                .environment(model)
                .preferredColorScheme(model.settings.theme.colorScheme)
        } label: {
            Image(nsImage: MenuBarIcon.image)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let dockPresence = DockPresence()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Built as a plain SwiftPM executable, so make sure we behave like a regular app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // Hide the Dock icon when the window closes; the app stays in the menu bar.
        dockPresence.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
