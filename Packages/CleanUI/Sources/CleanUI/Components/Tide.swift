import SwiftUI

// Tide signature visuals, after the Sunswell system: sky gradient, a sun (moon at night)
// over three waves, and rounded ring gauges with the number in the middle.

// MARK: - Waves

/// One wave band across the bottom of its frame. `crest` is the wave's top edge as a share of
/// the height, `phase` shifts the swell sideways so stacked waves don't line up.
public struct WaveShape: Shape {
    let crest: CGFloat
    let swell: CGFloat
    let phase: CGFloat

    public init(crest: CGFloat, swell: CGFloat = 0.08, phase: CGFloat = 0) {
        self.crest = crest
        self.swell = swell
        self.phase = phase
    }

    public func path(in rect: CGRect) -> Path {
        var p = Path()
        let y = rect.minY + rect.height * crest
        let a = rect.height * swell
        let w = rect.width
        p.move(to: CGPoint(x: rect.minX, y: y))
        p.addCurve(to: CGPoint(x: rect.minX + w * 0.55, y: y + a * 0.6),
                   control1: CGPoint(x: rect.minX + w * (0.18 + phase), y: y - a),
                   control2: CGPoint(x: rect.minX + w * (0.36 + phase), y: y - a))
        p.addCurve(to: CGPoint(x: rect.maxX, y: y),
                   control1: CGPoint(x: rect.minX + w * (0.72 + phase / 2), y: y + a * 1.6),
                   control2: CGPoint(x: rect.minX + w * 0.9, y: y + a))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

/// Sky gradient with two soft waves at the bottom: the backdrop for hero cards.
public struct TideBackdrop: View {
    let showSun: Bool

    public init(showSun: Bool = true) {
        self.showSun = showSun
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topTrailing) {
                LinearGradient(colors: [Palette.skyTop, Palette.skyBottom], startPoint: .top, endPoint: .bottom)
                if showSun {
                    Circle()
                        .fill(Palette.sun.opacity(0.9))
                        .frame(width: 40, height: 40)
                        .shadow(color: Palette.sun.opacity(0.4), radius: 20)
                        .offset(x: -geo.size.width * 0.4, y: 22)
                }
                WaveShape(crest: 0.62, swell: 0.09, phase: 0.04).fill(Palette.waveBack)
                WaveShape(crest: 0.78, swell: 0.07, phase: -0.05).fill(Palette.waveFront)
            }
        }
    }
}

/// Rounded-square app emblem: sun (moon at night) over three waves.
public struct TideEmblem: View {
    let size: CGFloat

    public init(size: CGFloat = 28) {
        self.size = size
    }

    public var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [Palette.skyTop, Palette.waveBack], startPoint: .top, endPoint: .bottom)
            Circle()
                .fill(Palette.sun)
                .frame(width: size * 0.38, height: size * 0.38)
                .padding(.top, size * 0.2)
            WaveShape(crest: 0.58, swell: 0.08).fill(Palette.waveFront)
            WaveShape(crest: 0.7, swell: 0.07, phase: 0.05).fill(Palette.accent.opacity(0.75))
            WaveShape(crest: 0.83, swell: 0.06, phase: -0.04).fill(Palette.accentFill)
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        .accessibilityHidden(true)
    }
}

// MARK: - Ring gauge

/// Ring with a rounded number in the middle (Sunswell "recovery ring"). `fraction` 0...1.
public struct ProgressRing<Center: View>: View {
    let fraction: Double
    let color: Color
    let lineWidth: CGFloat
    let center: Center

    public init(_ fraction: Double, color: Color = Palette.accent, lineWidth: CGFloat = 9, @ViewBuilder center: () -> Center) {
        self.fraction = fraction
        self.color = color
        self.lineWidth = lineWidth
        self.center = center()
    }

    public var body: some View {
        ZStack {
            Circle().stroke(Palette.fillTrack, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.001, min(1, fraction)))
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.6), value: fraction)
            center
        }
        .padding(lineWidth / 2)
    }
}

public extension ProgressRing where Center == Text {
    /// Ring showing the share as "74%".
    init(percent fraction: Double, color: Color = Palette.accent, lineWidth: CGFloat = 9, fontSize: CGFloat = 20) {
        self.init(fraction, color: color, lineWidth: lineWidth) {
            Text("\(Int((fraction * 100).rounded()))%").font(Typo.number(fontSize)).foregroundColor(Palette.textPrimary)
        }
    }
}

// MARK: - Window backdrop

/// The main window's background: a faint sky at the top fading to the page color.
public struct TideWindowBackground: View {
    public init() {}

    public var body: some View {
        LinearGradient(stops: [
            .init(color: Palette.skyTop, location: 0),
            .init(color: Palette.backgroundPrimary, location: 0.35),
        ], startPoint: .top, endPoint: .bottom)
    }
}
