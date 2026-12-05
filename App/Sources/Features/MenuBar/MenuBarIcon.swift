import AppKit
import CleanUI
import SwiftUI

/// Menu bar status icon: the app icon's broom of waves and sparkle as an 18 pt monochrome
/// template, so macOS tints it for light, dark and highlighted menu bars. Drawn in code (no asset
/// needed in either the SwiftPM or the Xcode build). Geometry follows
/// design/app-icon/variants/broom-light.svg (same 35 degree tilt), simplified for 18 pt.
enum MenuBarIcon {
    @MainActor static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            guard let context = NSGraphicsContext.current else { return false }
            NSColor.black.setFill()
            NSColor.black.setStroke()

            // The broom in the drawing's own units (handle up, bristles down), tilted like the icon.
            context.saveGraphicsState()
            let transform = NSAffineTransform()
            transform.translateX(by: 10.2, yBy: 9.3)
            transform.rotate(byDegrees: 35)
            transform.scale(by: 0.0235)
            transform.concat()

            // Handle and binding.
            NSBezierPath(roundedRect: NSRect(x: -38, y: -440, width: 76, height: 440), xRadius: 38, yRadius: 38).fill()
            NSBezierPath(roundedRect: NSRect(x: -120, y: -30, width: 240, height: 92), xRadius: 34, yRadius: 34).fill()

            // Bristles: a fan whose lower edge ripples like a wave.
            let bristles = NSBezierPath()
            bristles.move(to: NSPoint(x: -100, y: 86))
            bristles.line(to: NSPoint(x: 100, y: 86))
            bristles.curve(to: NSPoint(x: 180, y: 320), controlPoint1: NSPoint(x: 130, y: 180), controlPoint2: NSPoint(x: 155, y: 260))
            bristles.curve(to: NSPoint(x: 0, y: 346), controlPoint1: NSPoint(x: 120, y: 356), controlPoint2: NSPoint(x: 60, y: 330))
            bristles.curve(to: NSPoint(x: -180, y: 320), controlPoint1: NSPoint(x: -60, y: 362), controlPoint2: NSPoint(x: -120, y: 356))
            bristles.curve(to: NSPoint(x: -100, y: 86), controlPoint1: NSPoint(x: -155, y: 260), controlPoint2: NSPoint(x: -130, y: 180))
            bristles.close()
            bristles.fill()

            // Wave lines cut through the bristles, the icon's three tide layers.
            context.compositingOperation = .destinationOut
            let waves = NSBezierPath()
            waves.lineWidth = 34
            waves.lineCapStyle = .round
            waves.move(to: NSPoint(x: -200, y: 205))
            waves.curve(to: NSPoint(x: 200, y: 190), controlPoint1: NSPoint(x: -90, y: 160), controlPoint2: NSPoint(x: 80, y: 250))
            waves.stroke()
            context.restoreGraphicsState()

            // Sparkle where the broom has swept.
            MenuBarIcon.sparkle(x: 3.4, y: 5.0, size: 2.7).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "CleanAnalog"
        return image
    }()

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

/// The broom mark in an accent tile, for in-app headers (menu bar popover, onboarding).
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
