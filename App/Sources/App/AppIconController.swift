import AppKit

/// Puts the chosen app icon (Settings > General > App icon) in the Dock, in its light or dark
/// drawing to match the system appearance, and swaps it when the appearance changes.
///
/// Only the running app's Dock tile changes: rewriting the bundle icon would break the code
/// signature, so Finder and Launchpad keep the bundle icon (the light broom).
/// Drawings come from design/app-icon (render.py writes App/Resources/AppIcons).
@MainActor
final class AppIconController: NSObject {
    static let shared = AppIconController()
    static let defaultsKey = "appIcon"

    private var appearanceObservation: NSKeyValueObservation?

    func start() {
        apply()
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { _, _ in
            Task { @MainActor in AppIconController.shared.apply() }
        }
    }

    private var style: AppIconStyle {
        AppIconStyle(rawValue: UserDefaults.standard.string(forKey: Self.defaultsKey) ?? "") ?? .broom
    }

    /// The Dock follows the system appearance, not the app's own theme setting.
    private var isDark: Bool {
        NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    func apply() {
        NSApp.applicationIconImage = Self.image(for: style, dark: isDark)
    }

    /// The icon drawing for a style, or nil (the bundle icon) when the resource is missing.
    static func image(for style: AppIconStyle, dark: Bool) -> NSImage? {
        Bundle.main.image(forResource: "AppIcon-\(style.rawValue)-\(dark ? "dark" : "light")")
    }
}
