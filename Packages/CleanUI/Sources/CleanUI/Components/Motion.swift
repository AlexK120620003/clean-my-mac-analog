import CleanCoreKit
import SwiftUI

// Tide motion: soft, short and calm. Every animation here respects Reduce Motion.

public enum Motion {
    /// Switching screens and navigation highlights.
    public static let screen = Animation.smooth(duration: 0.32)
    /// Cards and results appearing.
    public static let reveal = Animation.smooth(duration: 0.42)
    /// Numbers ticking up while a scan runs.
    public static let counter = Animation.snappy(duration: 0.35)
    /// Selection pills sliding between tabs.
    public static let highlight = Animation.spring(response: 0.34, dampingFraction: 0.82)
}

// MARK: - Reveal on appear

/// Fades and lifts a view into place the first time it appears.
public struct RevealModifier: ViewModifier {
    let delay: Double
    let distance: CGFloat
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(delay: Double = 0, distance: CGFloat = 10) {
        self.delay = delay
        self.distance = distance
    }

    public func body(content: Content) -> some View {
        content
            .opacity(shown || reduceMotion ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : distance)
            .scaleEffect(shown || reduceMotion ? 1 : 0.985, anchor: .top)
            .onAppear {
                guard !shown else { return }
                withAnimation(Motion.reveal.delay(delay)) { shown = true }
            }
    }
}

public extension View {
    /// Soft fade-and-lift when the view first appears (results, cards, panels).
    func revealOnAppear(delay: Double = 0, distance: CGFloat = 10) -> some View {
        modifier(RevealModifier(delay: delay, distance: distance))
    }
}

/// Screen-to-screen transition: the new screen rises slightly while fading in.
public extension AnyTransition {
    static var tideScreen: AnyTransition {
        .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 12)).combined(with: .scale(scale: 0.992, anchor: .top)),
            removal: .opacity
        )
    }
}

// MARK: - Scan pulse

/// Sea-teal rings rippling out from a dot: the "scanning" signature in progress panels.
public struct ScanPulse: View {
    let size: CGFloat
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(size: CGFloat = 40, color: Color = Palette.accent) {
        self.size = size
        self.color = color
    }

    public var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            ZStack {
                ForEach(0..<3, id: \.self) { i in
                    let phase = (t / 1.8 + Double(i) / 3).truncatingRemainder(dividingBy: 1)
                    Circle()
                        .stroke(color.opacity(0.55 * (1 - phase)), lineWidth: 2)
                        .scaleEffect(0.35 + 0.65 * phase)
                }
                Circle().fill(color).frame(width: size * 0.32, height: size * 0.32)
                    .scaleEffect(1 + 0.08 * sin(t * 3.4))
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel("Scanning")
    }
}

// MARK: - Shimmer

/// A soft light sweep across a filled bar, so progress feels alive between updates.
public struct ShimmerModifier: ViewModifier {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public func body(content: Content) -> some View {
        content.overlay {
            if active && !reduceMotion {
                TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                    let t = context.date.timeIntervalSinceReferenceDate
                    let phase = (t / 1.6).truncatingRemainder(dividingBy: 1)
                    GeometryReader { geo in
                        LinearGradient(colors: [.white.opacity(0), .white.opacity(0.45), .white.opacity(0)], startPoint: .leading, endPoint: .trailing)
                            .frame(width: max(40, geo.size.width * 0.35))
                            .offset(x: (geo.size.width * 1.4) * phase - geo.size.width * 0.35)
                    }
                }
                .allowsHitTesting(false)
                .mask(content)
            }
        }
    }
}

public extension View {
    func shimmer(_ active: Bool = true) -> some View {
        modifier(ShimmerModifier(active: active))
    }
}

// MARK: - Count-up numbers

/// Byte size that counts up from zero when it appears and glides to new values after.
public struct CountUpBytes: View {
    let target: Int64
    @State private var shown: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(_ bytes: Int64) {
        self.target = bytes
    }

    public var body: some View {
        CountUpLabel(value: shown)
            .onAppear {
                if reduceMotion { shown = Double(target) } else { withAnimation(.smooth(duration: 0.9)) { shown = Double(target) } }
            }
            .onChange(of: target) { _, new in
                withAnimation(.smooth(duration: 0.6)) { shown = Double(new) }
            }
            .accessibilityLabel(ByteFormat.string(target))
    }
}

private struct CountUpLabel: View, @preconcurrency Animatable {
    var value: Double
    var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    var body: some View {
        Text(ByteFormat.string(Int64(value.rounded()))).monospacedDigit()
    }
}
