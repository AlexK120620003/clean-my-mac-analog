import AppKit
import SwiftUI

// Nocturne tokens from the Claude Design mockups (design/mockups, frame 1a "Tokens, type,
// components and icon map"). Names map 1:1 to the semantic names in the design spec.
// Every color is dynamic: dark and light values switch with the window appearance.

public extension Color {
    /// Builds a color that resolves per appearance (dark or light).
    static func dynamic(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight]).map {
                $0 == .darkAqua || $0 == .vibrantDark
            } == true ? dark : light
        })
    }
}

public extension NSColor {
    static func hex(_ value: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: alpha
        )
    }
}

/// Semantic color tokens. Use these, never raw hex values, in views.
public enum Palette {
    // Backgrounds and surfaces
    public static let backgroundPrimary = Color.dynamic(dark: .hex(0x161826), light: .hex(0xEEF0F9))
    public static let backgroundSidebar = Color.dynamic(dark: .hex(0x1B1D2B), light: .hex(0xE3E6F2))
    public static let surfaceCard = Color.dynamic(dark: .hex(0x232532), light: .hex(0xF8F9FF))
    public static let surfaceRaised = Color.dynamic(dark: .hex(0x2B2D3B), light: .hex(0xE8EBF6))
    /// Row hover, bar tracks, wells.
    public static let fillTrack = Color.dynamic(dark: .hex(0xE9E9ED, alpha: 0.07), light: .hex(0x292B31, alpha: 0.07))
    /// Hairlines.
    public static let separator = Color.dynamic(dark: .hex(0xE9E9ED, alpha: 0.09), light: .hex(0x292B31, alpha: 0.09))
    /// Stronger hairline: secondary button borders, unchecked boxes on surfaces.
    public static let separatorStrong = Color.dynamic(dark: .hex(0xE9E9ED, alpha: 0.16), light: .hex(0x292B31, alpha: 0.16))
    public static let scrim = Color.dynamic(dark: .hex(0x161826, alpha: 0.6), light: .hex(0x292B31, alpha: 0.25))

    // Text
    public static let textPrimary = Color.dynamic(dark: .hex(0xE9E9ED), light: .hex(0x292B31))
    public static let textSecondary = Color.dynamic(dark: .hex(0xB2B6CA), light: .hex(0x595D6C))
    public static let textTertiary = Color.dynamic(dark: .hex(0x8D91A5), light: .hex(0x6B6F80))

    // Accent (one blurple; buttons are outlined, never filled)
    public static let accent = Color.dynamic(dark: .hex(0x9184D9), light: .hex(0x796CBF))
    public static let accentText = Color.dynamic(dark: .hex(0xB5ABFC), light: .hex(0x5D5294))
    public static let accentSoft = Color.dynamic(dark: .hex(0x2B2741), light: .hex(0xE7E5FE))
    public static let accentTint = Color.dynamic(dark: .hex(0x423A6A), light: .hex(0xD2CEFD))
    public static let accentPressed = Color.dynamic(dark: .hex(0x796CBF), light: .hex(0x796CBF))
    public static let onAccent = Color.dynamic(dark: .hex(0x161826), light: .hex(0xF8F9FF))

    // Risk (always paired with an icon and a label, never color alone)
    public static let riskSafe = Color.dynamic(dark: .hex(0x7FCFA6), light: .hex(0x2C8459))
    public static let riskSafeSoft = Color.dynamic(dark: .hex(0x7FCFA6, alpha: 0.13), light: .hex(0x2C8459, alpha: 0.11))
    public static let riskReview = Color.dynamic(dark: .hex(0xE3BF72), light: .hex(0x9A6A10))
    public static let riskReviewSoft = Color.dynamic(dark: .hex(0xE3BF72, alpha: 0.13), light: .hex(0x9A6A10, alpha: 0.11))
    public static let riskCaution = Color.dynamic(dark: .hex(0xEF9A86), light: .hex(0xB4472F))
    public static let riskCautionSoft = Color.dynamic(dark: .hex(0xEF9A86, alpha: 0.14), light: .hex(0xB4472F, alpha: 0.10))

    // Data visualization: chart and map categories
    public static let viz1 = Color.dynamic(dark: .hex(0x9184D9), light: .hex(0x796CBF))
    public static let viz2 = Color.dynamic(dark: .hex(0xC9C2FD), light: .hex(0xB5ABFC))
    public static let viz3 = Color.dynamic(dark: .hex(0x5D5294), light: .hex(0x423A6A))
    public static let viz4 = Color.dynamic(dark: .hex(0x6B6F82), light: .hex(0x9397AB))
    public static let viz: [Color] = [viz1, viz2, viz3, viz4]

    // Traffic-light dots are system chrome; listed for the onboarding illustration only.
}

/// Type scale (design: Inter, shipped as the system font SF Pro, which is metrically close
/// and native). Weights stop at medium: hierarchy comes from size and space.
public enum Typo {
    public static let display = Font.system(size: 28, weight: .medium)
    public static let title2 = Font.system(size: 22, weight: .medium)
    public static let headline = Font.system(size: 15, weight: .medium)
    public static let body = Font.system(size: 13)
    public static let bodyMedium = Font.system(size: 13, weight: .medium)
    public static let callout = Font.system(size: 12.5)
    public static let caption = Font.system(size: 12)
    public static let captionMedium = Font.system(size: 12, weight: .medium)
    public static let caption2 = Font.system(size: 11, weight: .medium)
    public static let mono = Font.system(size: 11.5, design: .monospaced)
    public static let monoSmall = Font.system(size: 11, design: .monospaced)
    /// Big numbers in stat tiles.
    public static func number(_ size: CGFloat) -> Font { .system(size: size, weight: .medium).monospacedDigit() }
}

/// Spacing scale in points. 28 is the page gutter, 20 the card gap.
public enum Space {
    public static let xxs: CGFloat = 4
    public static let xs: CGFloat = 8
    public static let s: CGFloat = 12
    public static let m: CGFloat = 16
    public static let l: CGFloat = 20
    public static let gutter: CGFloat = 28
}

/// Corner radii: 6 rows and badges, 8 buttons, 10 callouts, 12 cards and window, 14 hero and dialogs.
public enum Radius {
    public static let row: CGFloat = 6
    public static let button: CGFloat = 8
    public static let callout: CGFloat = 10
    public static let card: CGFloat = 12
    public static let hero: CGFloat = 14
}

public enum Metrics {
    public static let windowDefault = CGSize(width: 1200, height: 780)
    public static let windowMinimum = CGSize(width: 960, height: 640)
    public static let sidebarWidth: CGFloat = 228
    public static let menuBarPopover = CGSize(width: 360, height: 520)
    /// Companion panel next to the menu bar popover, same height, 8 pt gap.
    public static let detailPanel = CGSize(width: 360, height: 520)
    public static let detailPanelGap: CGFloat = 8
}
