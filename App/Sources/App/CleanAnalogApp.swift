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

        MenuBarExtra("CleanAnalog", systemImage: "sparkles", isInserted: Binding(
            get: { model.settings.showMenuBarIcon },
            set: { model.settings.showMenuBarIcon = $0 }
        )) {
            MenuBarView()
                .environment(model)
                .preferredColorScheme(model.settings.theme.colorScheme)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Built as a plain SwiftPM executable, so make sure we behave like a regular app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
