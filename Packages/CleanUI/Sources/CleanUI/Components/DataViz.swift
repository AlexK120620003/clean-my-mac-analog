import CleanCoreKit
import SwiftUI

// MARK: - Sparkline

/// Line plus soft area fill. `min`/`max` default to the data range.
public struct Sparkline: View {
    let values: [Double]
    let color: Color
    let fillOpacity: Double
    let lineWidth: CGFloat
    let minValue: Double?
    let maxValue: Double?
    let dashed: Bool

    public init(_ values: [Double], color: Color = Palette.accent, fillOpacity: Double = 0.18, lineWidth: CGFloat = 1.5,
                min: Double? = nil, max: Double? = nil, dashed: Bool = false) {
        self.values = values
        self.color = color
        self.fillOpacity = fillOpacity
        self.lineWidth = lineWidth
        self.minValue = min
        self.maxValue = max
        self.dashed = dashed
    }

    public var body: some View {
        GeometryReader { geo in
            let pts = points(in: geo.size)
            ZStack {
                if fillOpacity > 0, pts.count > 1 {
                    Path { p in
                        p.move(to: CGPoint(x: pts[0].x, y: geo.size.height))
                        pts.forEach { p.addLine(to: $0) }
                        p.addLine(to: CGPoint(x: pts.last!.x, y: geo.size.height))
                        p.closeSubpath()
                    }
                    .fill(color.opacity(fillOpacity))
                }
                Path { p in
                    guard let first = pts.first else { return }
                    p.move(to: first)
                    pts.dropFirst().forEach { p.addLine(to: $0) }
                }
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round, dash: dashed ? [3, 3] : []))
            }
        }
    }

    private func points(in size: CGSize) -> [CGPoint] {
        guard values.count > 1 else { return [] }
        let lo = minValue ?? values.min() ?? 0
        let hi = maxValue ?? values.max() ?? 1
        let range = max(hi - lo, 0.0001)
        return values.enumerated().map { i, v in
            let x = CGFloat(i) / CGFloat(values.count - 1) * size.width
            let clamped = Swift.min(Swift.max(v, lo), hi)
            let y = size.height - 2 - CGFloat((clamped - lo) / range) * (size.height - 4)
            return CGPoint(x: x, y: y)
        }
    }
}

// MARK: - Stat tile

/// Monitor/Overview tile: icon + label, big value, caption, optional sparkline.
public struct StatTile: View {
    let symbol: String
    let label: String
    let value: String
    let caption: String
    let series: [Double]
    let color: Color

    public init(symbol: String, label: String, value: String, caption: String, series: [Double] = [], color: Color = Palette.accent) {
        self.symbol = symbol
        self.label = label
        self.value = value
        self.caption = caption
        self.series = series
        self.color = color
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(label, systemImage: symbol)
                .labelStyle(TightLabelStyle())
                .font(Typo.caption)
                .foregroundStyle(Palette.textSecondary)
            HStack(alignment: .bottom, spacing: 10) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(value).font(Typo.number(19)).foregroundStyle(Palette.textPrimary)
                    Text(caption).font(.system(size: 11.5)).foregroundStyle(Palette.textTertiary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !series.isEmpty {
                    Sparkline(series, color: color).frame(width: 84, height: 30)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Palette.surfaceCard, in: RoundedRectangle(cornerRadius: Radius.card))
    }
}

// MARK: - Segmented bar

public struct BarSegment: Identifiable, Sendable {
    public let id: String
    public let label: String
    public let value: Double
    public let color: Color
    public let hatched: Bool
    public let detail: String

    public init(_ label: String, value: Double, color: Color, hatched: Bool = false, detail: String = "") {
        self.id = label
        self.label = label
        self.value = value
        self.color = color
        self.hatched = hatched
        self.detail = detail
    }
}

/// Horizontal stacked bar (disk usage, memory breakdown). Remaining space shows the track.
public struct SegmentedBar: View {
    let segments: [BarSegment]
    let total: Double
    let height: CGFloat
    let gap: CGFloat

    public init(_ segments: [BarSegment], total: Double, height: CGFloat = 16, gap: CGFloat = 2) {
        self.segments = segments
        self.total = total
        self.height = height
        self.gap = gap
    }

    public var body: some View {
        GeometryReader { geo in
            HStack(spacing: gap) {
                ForEach(segments) { seg in
                    let width = max(0, geo.size.width * CGFloat(seg.value / max(total, 1)) - gap)
                    Group {
                        if seg.hatched {
                            Hatch(color: seg.color)
                        } else {
                            Rectangle().fill(seg.color)
                        }
                    }
                    .frame(width: width)
                    .help("\(seg.label) \(seg.detail)")
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: height)
        .background(Palette.fillTrack)
        .clipShape(RoundedRectangle(cornerRadius: height >= 12 ? 5 : height / 2))
    }
}

/// Diagonal hatch for estimates and "no access" areas.
public struct Hatch: View {
    let color: Color
    let spacing: CGFloat
    let lineWidth: CGFloat

    public init(color: Color, spacing: CGFloat = 4, lineWidth: CGFloat = 1.5) {
        self.color = color
        self.spacing = spacing
        self.lineWidth = lineWidth
    }

    public var body: some View {
        Canvas { ctx, size in
            var path = Path()
            var x: CGFloat = -size.height
            while x < size.width {
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += spacing
            }
            ctx.stroke(path, with: .color(color), lineWidth: lineWidth)
        }
        .clipped()
    }
}

/// Legend entry: colored square, label, value.
public struct LegendItem: View {
    let color: Color
    let label: String
    let value: String
    let hatched: Bool

    public init(color: Color, label: String, value: String, hatched: Bool = false) {
        self.color = color
        self.label = label
        self.value = value
        self.hatched = hatched
    }

    public var body: some View {
        HStack(spacing: 6) {
            Group {
                if hatched { Hatch(color: color, spacing: 3, lineWidth: 1) } else { color }
            }
            .frame(width: 9, height: 9)
            .clipShape(RoundedRectangle(cornerRadius: 3))
            Text(label).foregroundStyle(Palette.textSecondary)
            Text(value).monospacedDigit().foregroundStyle(Palette.textPrimary)
        }
        .font(Typo.caption)
    }
}

/// Thin progress/size bar (sidebar disk meter, Space Map rows).
public struct MeterBar: View {
    let fraction: Double
    let color: Color
    let height: CGFloat

    public init(_ fraction: Double, color: Color = Palette.accent, height: CGFloat = 4) {
        self.fraction = fraction
        self.color = color
        self.height = height
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.fillTrack)
                Capsule().fill(color).frame(width: geo.size.width * CGFloat(min(max(fraction, 0), 1)))
            }
        }
        .frame(height: height)
    }
}
