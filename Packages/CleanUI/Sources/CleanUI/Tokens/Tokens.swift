import AppKit
import SwiftUI

// Tide tokens, after the "Sunswell" visual system v1 (sun over waves: a light day theme,
// a night sea in dark). Names stay the semantic ones from the design spec, so views keep
// using them. Every color is dynamic: dark and light values switch with the window appearance.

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
    // Sky and sea: the window backdrop and the hero illustrations
    public static let skyTop = Color.dynamic(dark: .hex(0x07152A), light: .hex(0xDCEFF5))
    public static let skyBottom = Color.dynamic(dark: .hex(0x0D2C48), light: .hex(0xF4F8F6))
    public static let waveBack = Color.dynamic(dark: .hex(0x0F3A55), light: .hex(0xD3EFEC))
    public static let waveFront = Color.dynamic(dark: .hex(0x135468), light: .hex(0xB4E4DF))
    public static let sun = Color.dynamic(dark: .hex(0xE6EBFF), light: .hex(0xFFB547))

    // Backgrounds and surfaces
    public static let backgroundPrimary = Color.dynamic(dark: .hex(0x0B2440), light: .hex(0xF4F8F6))
    public static let backgroundSidebar = Color.dynamic(dark: .hex(0x081A31), light: .hex(0xE6F2F2))
    public static let surfaceCard = Color.dynamic(dark: .hex(0x1A3550), light: .hex(0xFFFFFF))
    public static let surfaceRaised = Color.dynamic(dark: .hex(0x23405A), light: .hex(0xEDF3F4))
    /// Card edge: a hairline in dark, a faint ink line in light.
    public static let cardEdge = Color.dynamic(dark: .hex(0xFFFFFF, alpha: 0.08), light: .hex(0x0B2A3A, alpha: 0.05))
    /// Soft drop under cards in light; none at night.
    public static let cardShadow = Color.dynamic(dark: .hex(0x000000, alpha: 0), light: .hex(0x0B2A3A, alpha: 0.06))
    /// Row hover, bar tracks, ring tracks, wells.
    public static let fillTrack = Color.dynamic(dark: .hex(0xFFFFFF, alpha: 0.08), light: .hex(0x0B2A3A, alpha: 0.06))
    /// Hairlines.
    public static let separator = Color.dynamic(dark: .hex(0xFFFFFF, alpha: 0.08), light: .hex(0x0B2A3A, alpha: 0.08))
    /// Stronger hairline: secondary button borders, unchecked boxes on surfaces.
    public static let separatorStrong = Color.dynamic(dark: .hex(0xFFFFFF, alpha: 0.16), light: .hex(0x0B2A3A, alpha: 0.16))
    public static let scrim = Color.dynamic(dark: .hex(0x041022, alpha: 0.6), light: .hex(0x0B2A3A, alpha: 0.22))

    // Text
    public static let textPrimary = Color.dynamic(dark: .hex(0xEAF4F7), light: .hex(0x0B2A3A))
    public static let textSecondary = Color.dynamic(dark: .hex(0xA9C0CC), light: .hex(0x4A6472))
    public static let textTertiary = Color.dynamic(dark: .hex(0x86A0AF), light: .hex(0x5F7785))

    // Accent: sea teal. Primary buttons are filled with `accentFill`, which keeps white
    // (light) or ink (dark) text above 4.5:1.
    public static let accent = Color.dynamic(dark: .hex(0x5FE0B7), light: .hex(0x12A39A))
    public static let accentText = Color.dynamic(dark: .hex(0x5FE0B7), light: .hex(0x0C7E77))
    public static let accentFill = Color.dynamic(dark: .hex(0x5FE0B7), light: .hex(0x0C7E77))
    public static let accentSoft = Color.dynamic(dark: .hex(0x5FE0B7, alpha: 0.14), light: .hex(0x12A39A, alpha: 0.12))
    public static let accentTint = Color.dynamic(dark: .hex(0x5FE0B7, alpha: 0.24), light: .hex(0x12A39A, alpha: 0.22))
    public static let accentPressed = Color.dynamic(dark: .hex(0x3FC79D), light: .hex(0x0A6862))
    public static let onAccent = Color.dynamic(dark: .hex(0x052A24), light: .hex(0xFFFFFF))

    // Risk (always paired with an icon and a label, never color alone)
    public static let riskSafe = Color.dynamic(dark: .hex(0x6FE3BE), light: .hex(0x14805C))
    public static let riskSafeSoft = Color.dynamic(dark: .hex(0x6FE3BE, alpha: 0.14), light: .hex(0x14805C, alpha: 0.11))
    public static let riskReview = Color.dynamic(dark: .hex(0xFFD15C), light: .hex(0x8A5A00))
    public static let riskReviewSoft = Color.dynamic(dark: .hex(0xFFD15C, alpha: 0.14), light: .hex(0xF2A516, alpha: 0.16))
    public static let riskCaution = Color.dynamic(dark: .hex(0xFF8A7A), light: .hex(0xC0392F))
    public static let riskCautionSoft = Color.dynamic(dark: .hex(0xFF8A7A, alpha: 0.15), light: .hex(0xD9483D, alpha: 0.11))

    // Data visualization: chart and map categories (teal, sky, sleep indigo, strain orange)
    public static let viz1 = Color.dynamic(dark: .hex(0x5FE0B7), light: .hex(0x12A39A))
    public static let viz2 = Color.dynamic(dark: .hex(0x6FD0F7), light: .hex(0x1D8FC4))
    public static let viz3 = Color.dynamic(dark: .hex(0xAAB6FF), light: .hex(0x4B5BD6))
    public static let viz4 = Color.dynamic(dark: .hex(0xFFB547), light: .hex(0xE8833A))
    public static let viz: [Color] = [viz1, viz2, viz3, viz4]
    /// No data / not determined.
    public static let muted = Color.dynamic(dark: .hex(0x5E7889), light: .hex(0x9AAEB8))
}

/// Type scale: SF Pro for text, SF Pro Rounded with tabular digits for numbers (Tide).
/// Titles are bold, headlines semibold.
public enum Typo {
    public static let display = Font.system(size: 30, weight: .bold)
    public static let title2 = Font.system(size: 24, weight: .bold)
    public static let headline = Font.system(size: 15, weight: .semibold)
    public static let body = Font.system(size: 13)
    public static let bodyMedium = Font.system(size: 13, weight: .semibold)
    public static let callout = Font.system(size: 12.5)
    public static let caption = Font.system(size: 12)
    public static let captionMedium = Font.system(size: 12, weight: .semibold)
    public static let caption2 = Font.system(size: 11, weight: .semibold)
    public static let mono = Font.system(size: 11.5, design: .monospaced)
    public static let monoSmall = Font.system(size: 11, design: .monospaced)
    /// Big numbers in stat tiles, rings and heroes: rounded, bold, tabular.
    public static func number(_ size: CGFloat) -> Font {
        .system(size: size, weight: size >= 40 ? .heavy : .bold, design: .rounded).monospacedDigit()
    }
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

/// Corner radii (Tide is soft): 8 rows, 10 buttons (most buttons are capsules), 12 callouts,
/// 16 cards, 22 hero and dialogs.
public enum Radius {
    public static let row: CGFloat = 8
    public static let button: CGFloat = 10
    public static let callout: CGFloat = 12
    public static let card: CGFloat = 16
    public static let hero: CGFloat = 22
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
