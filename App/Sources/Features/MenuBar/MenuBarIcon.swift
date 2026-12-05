import AppKit
import CleanUI
import SwiftUI

/// Menu bar status icons: the app icon chosen in Settings (broom, disk, Mac, whirlpool) as 18 pt
/// monochrome templates, so macOS tints them for light, dark and highlighted menu bars. Drawn in
/// code (no asset needed in either the SwiftPM or the Xcode build). Geometry follows
/// design/app-icon/variants, simplified for 18 pt.
enum MenuBarIcon {
    /// The glyph for an app icon style.
    @MainActor static func image(for style: AppIconStyle) -> NSImage {
        switch style {
        case .broom: broom
        case .disk: disk
        case .mac: mac
        case .whirlpool: whirlpool
        }
    }

    @MainActor static var image: NSImage { broom }

    private static func template(_ draw: @escaping (NSGraphicsContext) -> Void) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            guard let context = NSGraphicsContext.current else { return false }
            NSColor.black.setFill()
            NSColor.black.setStroke()
            draw(context)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "CleanAnalog"
        return image
    }

    /// A platter with its tracks, washed by a wave (the "disk under a wave" icon).
    @MainActor private static let disk: NSImage = template { context in
        NSBezierPath(ovalIn: NSRect(x: 1.5, y: 1.5, width: 15, height: 15)).fill()
        context.compositingOperation = .destinationOut
        let track = NSBezierPath(ovalIn: NSRect(x: 4.2, y: 4.2, width: 9.6, height: 9.6))
        track.lineWidth = 0.9
        track.stroke()
        NSBezierPath(ovalIn: NSRect(x: 7.6, y: 7.6, width: 2.8, height: 2.8)).fill()
        let wave = NSBezierPath()
        wave.lineWidth = 1.4
        wave.lineCapStyle = .round
        wave.move(to: NSPoint(x: 1, y: 13))
        wave.curve(to: NSPoint(x: 17, y: 5), controlPoint1: NSPoint(x: 6, y: 9), controlPoint2: NSPoint(x: 11, y: 12))
        wave.stroke()
        context.compositingOperation = .sourceOver
        NSBezierPath(ovalIn: NSRect(x: 8.4, y: 8.4, width: 1.2, height: 1.2)).fill()
    }

    /// A Mac display with the sea on its screen (the "clean Mac" icon).
    @MainActor private static let mac: NSImage = template { context in
        NSBezierPath(roundedRect: NSRect(x: 1, y: 2.5, width: 16, height: 10.5), xRadius: 2, yRadius: 2).fill()
        context.compositingOperation = .destinationOut
        NSBezierPath(roundedRect: NSRect(x: 2.6, y: 4, width: 12.8, height: 7.4), xRadius: 0.8, yRadius: 0.8).fill()
        context.compositingOperation = .sourceOver
        let sea = NSBezierPath()
        sea.move(to: NSPoint(x: 2.6, y: 8.6))
        sea.curve(to: NSPoint(x: 15.4, y: 8), controlPoint1: NSPoint(x: 6, y: 6.6), controlPoint2: NSPoint(x: 11, y: 10.2))
        sea.line(to: NSPoint(x: 15.4, y: 11.4))
        sea.line(to: NSPoint(x: 2.6, y: 11.4))
        sea.close()
        sea.fill()
        NSBezierPath(ovalIn: NSRect(x: 10.6, y: 4.9, width: 2.2, height: 2.2)).fill()
        let stand = NSBezierPath()
        stand.move(to: NSPoint(x: 7.6, y: 13))
        stand.line(to: NSPoint(x: 10.4, y: 13))
        stand.line(to: NSPoint(x: 11, y: 15.4))
        stand.line(to: NSPoint(x: 7, y: 15.4))
        stand.close()
        stand.fill()
        NSBezierPath(roundedRect: NSRect(x: 5.2, y: 15, width: 7.6, height: 1.5), xRadius: 0.75, yRadius: 0.75).fill()
    }

    /// Three open rings turning around a dot (the "whirlpool" icon).
    @MainActor private static let whirlpool: NSImage = template { _ in
        for (radius, start, width) in [(7.0, 200.0, 1.7), (4.6, 20.0, 1.5), (2.3, 260.0, 1.3)] {
            let arc = NSBezierPath()
            arc.appendArc(withCenter: NSPoint(x: 9, y: 9), radius: radius, startAngle: start, endAngle: start + 250)
            arc.lineWidth = width
            arc.lineCapStyle = .round
            arc.stroke()
        }
        NSBezierPath(ovalIn: NSRect(x: 8.1, y: 8.1, width: 1.8, height: 1.8)).fill()
    }

    @MainActor private static let broom: NSImage = {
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
    var style: AppIconStyle = .broom

    var body: some View {
        Image(nsImage: MenuBarIcon.image(for: style))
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
