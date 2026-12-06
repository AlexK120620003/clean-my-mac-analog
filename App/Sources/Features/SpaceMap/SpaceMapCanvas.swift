import CleanCoreKit
import CleanUI
import SwiftUI

// Space Map rendering (mockups 1g treemap, 1h sunburst). Layout is computed once per
// (items, size, mode) by `MapLayoutCache`; the Canvas only paints the cached tiles or arcs,
// hover and clicks hit-test against the same arrays.

/// One block on the map: a child of the current folder (with its own children for the
/// second level), or a top-level entry that finished while scanning.
struct MapItem: Identifiable, Sendable, Hashable {
    /// Tree index; negative for synthetic items shown while scanning.
    let id: Int
    let name: String
    let kind: DiskNodeKind
    let size: Int64
    /// Layout weight. Equals `size`, except "No access" folders get a minimum visible area.
    let weight: Double
    let itemCount: Int
    let modified: Date?
    var children: [MapItem]

    var isDrillable: Bool { id >= 0 && kind == .directory && !children.isEmpty }
}

enum MapMode: Hashable { case treemap, sunburst }

struct TreemapTile: Sendable {
    let item: MapItem
    /// Frame tile this tile sits in (second level), nil for top-level tiles.
    let parent: MapItem?
    let rect: CGRect
    let color: Color
    let isFrame: Bool
}

struct SunburstArc: Sendable {
    let item: MapItem
    let parent: MapItem?
    let r0: CGFloat, r1: CGFloat
    let a0: Double, a1: Double
    let color: Color
}

// MARK: - Layout

enum MapLayout {
    static let topLimit = 400
    static let innerLimit = 60
    static let minTile: CGFloat = 3
    /// 0.5 degree.
    static let minArc = 0.5 * .pi / 180

    static func baseColor(_ index: Int, kind: DiskNodeKind) -> Color {
        if kind == .smallFiles { return Palette.viz4 }
        return Palette.viz[[2, 0, 1, 3][index % 4]]
    }

    static func treemap(_ items: [MapItem], size: CGSize) -> [TreemapTile] {
        let top = Array(items.prefix(topLimit))
        let rects = Squarify.layout(top.map(\.weight), in: CGRect(origin: .zero, size: size))
        var out: [TreemapTile] = []
        for (i, (item, r)) in zip(top, rects).enumerated() {
            guard r.width >= minTile, r.height >= minTile else { continue }
            let color = baseColor(i, kind: item.kind)
            let frame = item.kind == .directory && item.children.count > 1 && r.width > 80 && r.height > 60
            var stripped = item
            stripped.children = []
            out.append(TreemapTile(item: item, parent: nil, rect: r.insetBy(dx: 2, dy: 2), color: color, isFrame: frame))
            guard frame else { continue }
            let inner = CGRect(x: r.minX + 5, y: r.minY + 25, width: r.width - 10, height: r.height - 30)
            let kids = Array(item.children.prefix(innerLimit))
            // Children weights may not add up to the parent (merged small files, rounding): scale to the parent.
            let childRects = Squarify.layout(kids.map(\.weight), in: inner)
            for (kid, cr) in zip(kids, childRects) where cr.width >= minTile && cr.height >= minTile {
                let kidColor = kid.kind == .smallFiles ? Palette.viz4 : color
                out.append(TreemapTile(item: kid, parent: stripped, rect: cr.insetBy(dx: 1.5, dy: 1.5), color: kidColor, isFrame: false))
            }
        }
        return out
    }

    static func sunburst(_ items: [MapItem], size: CGSize) -> [SunburstArc] {
        let top = Array(items.prefix(topLimit))
        let total = top.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return [] }
        let scale = min(size.width, size.height) / 572
        var out: [SunburstArc] = []
        var a = 0.0
        for (i, item) in top.enumerated() {
            let span = item.weight / total * .pi * 2
            defer { a += span }
            guard span >= minArc else { continue }
            let color = baseColor(i, kind: item.kind)
            var stripped = item
            stripped.children = []
            out.append(SunburstArc(item: item, parent: nil, r0: 70 * scale, r1: 170 * scale, a0: a, a1: a + span, color: color))
            guard item.kind == .directory else { continue }
            let kids = Array(item.children.prefix(innerLimit))
            let kidsTotal = kids.reduce(0) { $0 + $1.weight }
            guard kidsTotal > 0 else { continue }
            // Never overflow the parent's slice.
            let unit = span / max(kidsTotal, item.weight)
            var b = a
            for kid in kids {
                let s2 = kid.weight * unit
                if s2 >= minArc {
                    let kidColor = kid.kind == .smallFiles ? Palette.viz4 : color
                    out.append(SunburstArc(item: kid, parent: stripped, r0: 174 * scale, r1: 262 * scale, a0: b, a1: b + s2, color: kidColor))
                }
                b += s2
            }
        }
        return out
    }

    static func hitTreemap(_ tiles: [TreemapTile], at point: CGPoint) -> TreemapTile? {
        // Inner tiles come after their frame, so search from the end.
        tiles.last { $0.rect.contains(point) }
    }

    static func hitSunburst(_ arcs: [SunburstArc], at point: CGPoint, size: CGSize) -> SunburstArc? {
        let dx = Double(point.x - size.width / 2)
        let dy = Double(point.y - size.height / 2)
        let distance = CGFloat((dx * dx + dy * dy).squareRoot())
        // Angle from 12 o'clock, clockwise, in 0..<2pi (screen y grows downwards).
        var angle = atan2(dx, -dy)
        if angle < 0 { angle += .pi * 2 }
        return arcs.first { distance >= $0.r0 && distance <= $0.r1 && angle >= $0.a0 && angle < $0.a1 }
    }
}

/// Squarified treemap (Bruls, Huizing, van Wijk). Weights sorted descending; returns one rect
/// per weight, in the same order. Zero weights get an empty rect.
enum Squarify {
    static func layout(_ weights: [Double], in rect: CGRect) -> [CGRect] {
        var out = [CGRect](repeating: .zero, count: weights.count)
        let positive = weights.enumerated().filter { $0.element > 0 }
        let total = positive.reduce(0.0) { $0 + $1.element }
        guard total > 0, rect.width > 0, rect.height > 0 else { return out }
        let scale = Double(rect.width * rect.height) / total
        var rest = positive.map { ($0.offset, $0.element * scale) }[...]
        var row: [(Int, Double)] = []
        var area = rect

        func worst(_ r: [(Int, Double)], _ len: Double) -> Double {
            let s = r.reduce(0) { $0 + $1.1 }
            let mx = r.map(\.1).max() ?? 0
            let mn = r.map(\.1).min() ?? 1
            guard s > 0, len > 0, mn > 0 else { return .infinity }
            return max(len * len * mx / (s * s), s * s / (len * len * mn))
        }
        func place(_ r: [(Int, Double)]) {
            let s = r.reduce(0) { $0 + $1.1 }
            if area.width >= area.height {
                let cw = area.height > 0 ? s / Double(area.height) : 0
                var y = Double(area.minY)
                for (index, a) in r {
                    let h = cw > 0 ? a / cw : 0
                    out[index] = CGRect(x: area.minX, y: y, width: cw, height: h)
                    y += h
                }
                area = CGRect(x: area.minX + cw, y: area.minY, width: max(0, area.width - cw), height: area.height)
            } else {
                let rh = area.width > 0 ? s / Double(area.width) : 0
                var x = Double(area.minX)
                for (index, a) in r {
                    let w = rh > 0 ? a / rh : 0
                    out[index] = CGRect(x: x, y: area.minY, width: w, height: rh)
                    x += w
                }
                area = CGRect(x: area.minX, y: area.minY + rh, width: area.width, height: max(0, area.height - rh))
            }
        }
        while let next = rest.first {
            let len = Double(min(area.width, area.height))
            if row.isEmpty || worst(row + [next], len) <= worst(row, len) {
                row.append(next)
                rest = rest.dropFirst()
            } else {
                place(row)
                row = []
            }
        }
        if !row.isEmpty { place(row) }
        return out
    }
}

/// Keeps the last computed layout so hover redraws never recompute it.
@MainActor
final class MapLayoutCache {
    struct Key: Hashable {
        let revision: Int
        let mode: MapMode
        let width: Int
        let height: Int
    }

    private var key: Key?
    private(set) var tiles: [TreemapTile] = []
    private(set) var arcs: [SunburstArc] = []

    func update(revision: Int, mode: MapMode, size: CGSize, items: () -> [MapItem]) {
        let newKey = Key(revision: revision, mode: mode, width: Int(size.width.rounded()), height: Int(size.height.rounded()))
        guard newKey != key else { return }
        key = newKey
        switch mode {
        case .treemap:
            tiles = MapLayout.treemap(items(), size: size)
            arcs = []
        case .sunburst:
            arcs = MapLayout.sunburst(items(), size: size)
            tiles = []
        }
    }
}

// MARK: - Painting

enum MapPainter {
    static func hatch(_ rect: CGRect, spacing: CGFloat = 7) -> Path {
        var path = Path()
        var x = rect.minX - rect.height
        while x < rect.maxX {
            path.move(to: CGPoint(x: x, y: rect.maxY))
            path.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
            x += spacing
        }
        return path
    }

    /// Draws a one-line label inside `rect`, shortened with an ellipsis when it does not fit.
    /// Skipped when there is no room for even one letter.
    static func label(_ ctx: inout GraphicsContext, _ string: String, font: Font, color: Color, in rect: CGRect) {
        guard rect.width > 8, rect.height > 8 else { return }
        let context = ctx
        func resolved(_ string: String) -> GraphicsContext.ResolvedText {
            var text = context.resolve(Text(string).font(font))
            text.shading = .color(color)
            return text
        }
        let unlimited = CGSize(width: CGFloat.greatestFiniteMagnitude, height: rect.height)
        var text = resolved(string)
        if text.measure(in: unlimited).width > rect.width {
            let characters = Array(string)
            var low = 0, high = characters.count - 1
            while low < high {
                let middle = (low + high + 1) / 2
                if resolved(String(characters[..<middle]) + "…").measure(in: unlimited).width <= rect.width { low = middle } else { high = middle - 1 }
            }
            guard low > 0 else { return }
            text = resolved(String(characters[..<low]).trimmingCharacters(in: .whitespaces) + "…")
        }
        ctx.drawLayer { layer in
            layer.clip(to: Path(rect))
            layer.draw(text, at: CGPoint(x: rect.minX, y: rect.minY), anchor: .topLeading)
        }
    }

    static func paintTreemap(_ ctx: inout GraphicsContext, tiles: [TreemapTile], hover: Int?) {
        for tile in tiles {
            let r = tile.rect
            guard r.width > 0, r.height > 0 else { continue }
            let radius: CGFloat = tile.parent == nil ? min(8, r.width / 2, r.height / 2) : min(5, r.width / 2, r.height / 2)
            let shape = Path(roundedRect: r, cornerRadius: radius)
            let hovered = hover == tile.item.id
            ctx.fill(shape, with: .color(Palette.backgroundPrimary))
            if tile.item.kind == .noAccess {
                ctx.drawLayer { layer in
                    layer.clip(to: shape)
                    layer.stroke(hatch(r), with: .color(Palette.separatorStrong), lineWidth: 2)
                }
                ctx.stroke(shape, with: .color(Palette.separatorStrong), lineWidth: 1)
            } else {
                let fill: Double = tile.isFrame ? 0.22 : tile.parent == nil ? (hovered ? 0.74 : 0.62) : (hovered ? 0.78 : 0.58)
                ctx.fill(shape, with: .color(tile.color.opacity(fill)))
            }
            if hovered {
                ctx.stroke(Path(roundedRect: r.insetBy(dx: 0.75, dy: 0.75), cornerRadius: radius), with: .color(Palette.textPrimary), lineWidth: 1.5)
            }
            // Labels: name, then size when there is room (frames show only the name in their title bar).
            guard r.width > 54, r.height > 22 else { continue }
            let textRect = CGRect(x: r.minX + 7, y: r.minY + 5, width: r.width - 14, height: r.height - 10)
            label(&ctx, tile.item.name, font: .system(size: tile.parent == nil ? 12 : 11.5, weight: .medium),
                  color: Palette.textPrimary, in: CGRect(x: textRect.minX, y: textRect.minY, width: textRect.width, height: 16))
            if !tile.isFrame, r.height > (tile.parent == nil ? 40 : 36) {
                let sizeText = tile.item.kind == .noAccess ? "No access" : ByteFormat.string(tile.item.size)
                label(&ctx, sizeText, font: .system(size: 11).monospacedDigit(), color: Palette.textSecondary,
                      in: CGRect(x: textRect.minX, y: textRect.minY + 16, width: textRect.width, height: 15))
            }
        }
    }

    static func ring(center: CGPoint, r0: CGFloat, r1: CGFloat, a0: Double, a1: Double) -> Path {
        // Angles start at 12 o'clock and run clockwise, like the mockup.
        let start = Angle(radians: a0 - .pi / 2), end = Angle(radians: a1 - .pi / 2)
        var p = Path()
        p.addArc(center: center, radius: r1, startAngle: start, endAngle: end, clockwise: false)
        p.addArc(center: center, radius: r0, startAngle: end, endAngle: start, clockwise: true)
        p.closeSubpath()
        return p
    }

    static func paintSunburst(_ ctx: inout GraphicsContext, arcs: [SunburstArc], hover: Int?, size: CGSize) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        for arc in arcs {
            let shape = ring(center: center, r0: arc.r0, r1: arc.r1, a0: arc.a0, a1: arc.a1)
            let hovered = hover == arc.item.id
            ctx.fill(shape, with: .color(Palette.backgroundPrimary))
            if arc.item.kind == .noAccess {
                ctx.drawLayer { layer in
                    layer.clip(to: shape)
                    layer.stroke(hatch(shape.boundingRect), with: .color(Palette.separatorStrong), lineWidth: 2)
                }
            } else {
                let opacity = arc.parent == nil ? (hovered ? 0.8 : 0.62) : (hovered ? 0.7 : 0.4)
                ctx.fill(shape, with: .color(arc.color.opacity(opacity)))
            }
            ctx.stroke(shape, with: .color(Palette.backgroundPrimary), lineWidth: 1.5)
            if hovered {
                ctx.stroke(shape, with: .color(Palette.textPrimary), lineWidth: 1.2)
            }
        }
    }
}

// MARK: - Map view

/// The interactive map. Reports hover and clicks by item; the parent owns navigation.
struct SpaceMapCanvas: View {
    let items: [MapItem]
    let revision: Int
    let mode: MapMode
    let centerTitle: String
    let centerSize: Int64
    @Binding var hover: Int?
    let onClick: (_ item: MapItem, _ parent: MapItem?) -> Void
    let hint: (MapItem, MapItem?) -> String

    @State private var cache = MapLayoutCache()

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let _ = cache.update(revision: revision, mode: mode, size: size) { items }
            let tiles = cache.tiles
            let arcs = cache.arcs
            let hovered = hover
            let paintMode = mode
            ZStack(alignment: .topLeading) {
                Canvas { ctx, canvasSize in
                    switch paintMode {
                    case .treemap: MapPainter.paintTreemap(&ctx, tiles: tiles, hover: hovered)
                    case .sunburst: MapPainter.paintSunburst(&ctx, arcs: arcs, hover: hovered, size: canvasSize)
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover(coordinateSpace: .local) { phase in
                    switch phase {
                    case let .active(point): hover = hit(point, size: size, tiles: tiles, arcs: arcs)?.0.id
                    case .ended: hover = nil
                    }
                }
                .onTapGesture(coordinateSpace: .local) { point in
                    if case let (item, parent)? = hit(point, size: size, tiles: tiles, arcs: arcs) {
                        onClick(item, parent)
                    }
                }
                if mode == .sunburst {
                    VStack(spacing: 2) {
                        Text(ByteFormat.string(centerSize)).font(.system(size: 22, weight: .medium).monospacedDigit())
                        Text(centerTitle).font(Typo.caption).foregroundStyle(Palette.textTertiary).lineLimit(1)
                    }
                    .frame(maxWidth: 120)
                    .position(x: size.width / 2, y: size.height / 2)
                    .allowsHitTesting(false)
                }
                tooltip(size: size, tiles: tiles, arcs: arcs)
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        }
    }

    private func hit(_ point: CGPoint, size: CGSize, tiles: [TreemapTile], arcs: [SunburstArc]) -> (MapItem, MapItem?)? {
        switch mode {
        case .treemap:
            return MapLayout.hitTreemap(tiles, at: point).map { ($0.item, $0.parent) }
        case .sunburst:
            return MapLayout.hitSunburst(arcs, at: point, size: size).map { ($0.item, $0.parent) }
        }
    }

    @ViewBuilder
    private func tooltip(size: CGSize, tiles: [TreemapTile], arcs: [SunburstArc]) -> some View {
        if let hover {
            switch mode {
            case .treemap:
                if let tile = tiles.last(where: { $0.item.id == hover }) {
                    MapTooltip(item: tile.item, hint: hint(tile.item, tile.parent))
                        .offset(x: min(max(0, tile.rect.minX + 12), size.width - 200),
                                y: min(max(0, tile.rect.minY + (tile.parent == nil ? 24 : tile.rect.height * 0.4)), size.height - 84))
                        .allowsHitTesting(false)
                }
            case .sunburst:
                if let arc = arcs.first(where: { $0.item.id == hover }) {
                    let mid = (arc.a0 + arc.a1) / 2
                    let r = Double(arc.r0 + arc.r1) / 2
                    let x = size.width / 2 + CGFloat(r * sin(mid))
                    let y = size.height / 2 - CGFloat(r * cos(mid))
                    MapTooltip(item: arc.item, hint: hint(arc.item, arc.parent))
                        .offset(x: min(max(0, x), size.width - 200), y: min(max(0, y), size.height - 84))
                        .allowsHitTesting(false)
                }
            }
        }
    }
}

struct MapTooltip: View {
    let item: MapItem
    let hint: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.name).font(Typo.bodyMedium).lineLimit(1)
            Text(detail).font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textSecondary)
            Text(hint).font(.system(size: 11.5)).foregroundStyle(Palette.textTertiary)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(minWidth: 170, maxWidth: 260, alignment: .leading)
        .background(Palette.surfaceRaised, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.separatorStrong))
        .shadow(color: .black.opacity(0.4), radius: 14, y: 8)
        .fixedSize()
    }

    private var detail: String {
        if item.kind == .noAccess { return "No access" }
        return "\(ByteFormat.string(item.size)) · \(CountFormat.items(item.itemCount))"
    }
}
