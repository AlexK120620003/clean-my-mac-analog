import AppKit
import CleanUI
import SwiftUI

/// Menu bar status icon: the app icon's crescent and sparkle as an 18 pt monochrome template,
/// so macOS tints it for light, dark and highlighted menu bars. Drawn in code (no asset needed
/// in either the SwiftPM or the Xcode build). Geometry matches design/app-icon/AppIcon.svg.
enum MenuBarIcon {
    @MainActor static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
            NSGraphicsContext.saveGraphicsState()
            // Crescent: the moon disc minus a bite circle and a gap around the sparkle.
            MenuBarIcon.clipOutside(NSBezierPath(ovalIn: MenuBarIcon.circle(x: 10.6, y: 6.9, r: 5.2)), in: rect)
            MenuBarIcon.clipOutside(MenuBarIcon.sparkle(x: 12.6, y: 4.6, size: 3.4), in: rect)
            NSColor.black.setFill()
            NSBezierPath(ovalIn: MenuBarIcon.circle(x: 7.6, y: 10, r: 6.2)).fill()
            NSGraphicsContext.restoreGraphicsState()

            NSColor.black.setFill()
            MenuBarIcon.sparkle(x: 12.6, y: 4.6, size: 2.9).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "CleanAnalog"
        return image
    }()

    private static func circle(x: CGFloat, y: CGFloat, r: CGFloat) -> NSRect {
        NSRect(x: x - r, y: y - r, width: r * 2, height: r * 2)
    }

    /// Intersects the current clip with everything outside `shape`.
    private static func clipOutside(_ shape: NSBezierPath, in rect: NSRect) {
        let path = NSBezierPath(rect: rect)
        path.append(shape)
        path.windingRule = .evenOdd
        path.addClip()
    }

    /// Four-point sparkle with concave sides, centered at (x, y), tips `size` from the center.
    private static func sparkle(x: CGFloat, y: CGFloat, size s: CGFloat) -> NSBezierPath {
        let c = s * 0.2
        let path = NSBezierPath()
        path.move(to: NSPoint(x: x, y: y - s))
        path.curve(to: NSPoint(x: x + s, y: y), controlPoint1: NSPoint(x: x + c, y: y - c), controlPoint2: NSPoint(x: x + c, y: y - c))
        path.curve(to: NSPoint(x: x, y: y + s), controlPoint1: NSPoint(x: x + c, y: y + c), controlPoint2: NSPoint(x: x + c, y: y + c))
        path.curve(to: NSPoint(x: x - s, y: y), controlPoint1: NSPoint(x: x - c, y: y + c), controlPoint2: NSPoint(x: x - c, y: y + c))
        path.curve(to: NSPoint(x: x, y: y - s), controlPoint1: NSPoint(x: x - c, y: y - c), controlPoint2: NSPoint(x: x - c, y: y - c))
        path.close()
        return path
    }
}

/// The crescent mark in an accent tile, for in-app headers (menu bar popover, onboarding).
/// Same shape as the status item, so the app reads as one brand instead of a generic SF Symbol.
struct BrandTile: View {
    var size: CGFloat = 26

    var body: some View {
        Image(nsImage: MenuBarIcon.image)
            .renderingMode(.template)
            .resizable()
            .interpolation(.high)
            .frame(width: size * 0.62, height: size * 0.62)
            .foregroundStyle(Palette.accentText)
            .frame(width: size, height: size)
            .background(Palette.accentSoft, in: RoundedRectangle(cornerRadius: size >= 40 ? Radius.callout : 7))
            .accessibilityHidden(true)
    }
}
