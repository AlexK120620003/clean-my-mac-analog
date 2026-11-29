import CleanCoreKit
import CleanUI
import SwiftUI

/// Mockups 1g (treemap, hover, basket) and 1h (sunburst). Sample tree until WP2's DiskTreeService.
struct SpaceMapView: View {
    enum Mode: Hashable { case treemap, sunburst }

    @Environment(AppModel.self) private var app
    @State private var mode: Mode = .treemap
    @State private var path: [String] = []
    @State private var hover: String?
    @State private var basket: [DiskNode] = []

    private var root: DiskNode { SampleData.diskTree }

    private var current: DiskNode {
        var node = root
        for name in path {
            guard let next = node.children.first(where: { $0.name == name }) else { break }
            node = next
        }
        return node
    }

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader("Space Map", subtitle: "What takes up space on Macintosh HD. Click a block to go inside.") {
                SampleDataTag()
                SegmentedPill([(Mode.treemap, "Treemap", "square.grid.2x2"), (Mode.sunburst, "Sunburst", "circle.dashed.inset.filled")], selection: $mode)
            }
            .padding(.bottom, -2)
            breadcrumbs
            HStack(spacing: 0) {
                GeometryReader { geo in
                    ZStack(alignment: .topLeading) {
                        if mode == .treemap {
                            TreemapCanvas(node: current, size: geo.size, hover: $hover, onDrill: drill)
                        } else {
                            SunburstCanvas(node: current, size: geo.size, hover: $hover, onDrill: drill)
                        }
                    }
                }
                .padding(.leading, Space.gutter)
                .padding(.trailing, Space.l)
                .padding(.top, Space.m)
                .padding(.bottom, Space.l)
                .onHover { if !$0 { hover = nil } }
                sidePanel.frame(width: 300)
            }
            .topHairline()
        }
        .animation(.easeOut(duration: 0.2), value: path)
    }

    private func drill(_ node: DiskNode) {
        guard node.canDrill else { return }
        // Clicking a child inside a frame opens the frame's folder first.
        if current.children.contains(where: { $0.name == node.name }) {
            path.append(node.name)
        }
        hover = nil
    }

    // MARK: Breadcrumbs

    private var breadcrumbs: some View {
        HStack(spacing: 6) {
            Button { if !path.isEmpty { path.removeLast() } } label: {
                Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.textSecondary)
                    .frame(width: 28, height: 26)
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Palette.separatorStrong))
            }
            .buttonStyle(.plain)
            .disabled(path.isEmpty)
            let crumbs: [(String, String, Int)] = [("Macintosh HD", Symbol.disk, -2), ("Users", Symbol.folder, -1), (root.name, "house", 0)]
                + path.enumerated().map { ($1, Symbol.folder, $0 + 1) }
            ForEach(Array(crumbs.enumerated()), id: \.offset) { index, crumb in
                if index > 0 {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.textTertiary)
                }
                let isLast = index == crumbs.count - 1
                Button {
                    if crumb.2 >= 0 { path = Array(path.prefix(crumb.2)) }
                } label: {
                    Label(crumb.0, systemImage: crumb.1)
                        .labelStyle(TightLabelStyle())
                        .font(Typo.body)
                        .foregroundStyle(isLast ? Palette.textPrimary : Palette.textSecondary)
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .background(isLast ? Palette.fillTrack : .clear, in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
            }
            Spacer()
            Text("\(ByteFormat.string(current.size)) · \(CountFormat.items(current.itemCount))")
                .font(Typo.caption.monospacedDigit())
                .foregroundStyle(Palette.textTertiary)
        }
        .padding(.horizontal, Space.gutter)
        .padding(.bottom, Space.s)
    }

    // MARK: Side panel

    private var sidePanel: some View {
        let kids = current.sortedChildren
        let maxSize = Double(kids.first?.size ?? 1)
        return VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(current.name).font(Typo.bodyMedium)
                Text("by size").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                Spacer()
            }
            .padding(.horizontal, Space.m)
            .padding(.top, 14)
            .padding(.bottom, 8)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(kids.enumerated()), id: \.element.id) { index, node in
                        let inBasket = basket.contains { $0.name == node.name }
                        let highlighted = hover == node.name || hover?.hasSuffix("/" + node.name) == true
                        HStack(spacing: 10) {
                            VStack(spacing: 4) {
                                HStack(spacing: 8) {
                                    Image(systemName: node.isLocked ? "lock" : node.isFile || node.children.isEmpty && node.itemCount == 1 ? Symbol.file : Symbol.folder)
                                        .foregroundStyle(Palette.textSecondary)
                                    Text(node.name).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                    Text(ByteFormat.string(node.size)).font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textSecondary)
                                }
                                .font(Typo.body)
                                MeterBar(Double(node.size) / maxSize, color: node.isLocked ? Palette.textTertiary : Palette.viz[index % 4], height: 3)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { drill(node) }
                            Button {
                                guard !node.isLocked else { return }
                                if inBasket { basket.removeAll { $0.name == node.name } } else { basket.append(node) }
                            } label: {
                                Image(systemName: inBasket ? "checkmark" : "plus")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(inBasket ? Palette.accentText : Palette.textSecondary)
                                    .frame(width: 24, height: 24)
                                    .background(inBasket ? Palette.accentSoft : .clear, in: RoundedRectangle(cornerRadius: Radius.row))
                                    .overlay(RoundedRectangle(cornerRadius: Radius.row).strokeBorder(inBasket ? Palette.accent : Palette.separatorStrong))
                            }
                            .buttonStyle(.plain)
                            .help(node.isLocked ? "No access" : "Add to basket")
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(highlighted ? Palette.fillTrack : .clear, in: RoundedRectangle(cornerRadius: Radius.button))
                        .onHover { inside in if inside { hover = node.name } }
                    }
                }
                .padding(.horizontal, 8)
            }
            basketCard
        }
        .background(Palette.backgroundSidebar)
        .leadingHairline()
    }

    private var basketCard: some View {
        let total = basket.reduce(0) { $0 + $1.size }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: Symbol.basket).foregroundStyle(Palette.accentText)
                Text("Basket").font(Typo.bodyMedium).frame(maxWidth: .infinity, alignment: .leading)
                Text(basket.isEmpty ? "Empty" : "\(CountFormat.items(basket.count)) · \(ByteFormat.string(total))")
                    .font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textTertiary)
            }
            if basket.isEmpty {
                Text("Add folders or files with + and remove them together.").font(Typo.caption).foregroundStyle(Palette.textTertiary)
            } else {
                WrapLayout(spacing: 5, lineSpacing: 5) {
                    ForEach(basket) { node in
                        HStack(spacing: 5) {
                            Text(node.name).lineLimit(1)
                            Text(ByteFormat.string(node.size)).foregroundStyle(Palette.textTertiary)
                            Button { basket.removeAll { $0.name == node.name } } label: {
                                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.textSecondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .font(.system(size: 11.5))
                        .padding(.leading, 8)
                        .padding(.trailing, 5)
                        .frame(height: 22)
                        .background(Palette.accentSoft, in: RoundedRectangle(cornerRadius: Radius.row))
                    }
                }
            }
            Button {
                app.showToast("Sample data: Space Map removal arrives with the disk walker (WP2). Nothing changed.")
            } label: {
                Label("Move basket to Trash", systemImage: Symbol.trash)
            }
            .buttonStyle(CAButtonStyle(.primary, fullWidth: true))
            .disabled(basket.isEmpty)
        }
        .padding(Space.s)
        .background(Palette.surfaceCard, in: RoundedRectangle(cornerRadius: Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Radius.card).strokeBorder(Palette.separator))
        .padding(8)
    }
}

// MARK: - Treemap

struct Squarify {
    struct Cell { let node: DiskNode; let rect: CGRect }

    /// Squarified treemap (Bruls, Huizing, van Wijk). Input sorted by size, descending.
    static func layout(_ nodes: [DiskNode], in rect: CGRect) -> [Cell] {
        let total = nodes.reduce(0.0) { $0 + Double($1.size) }
        guard total > 0, rect.width > 0, rect.height > 0 else { return [] }
        let scale = Double(rect.width * rect.height) / total
        var rest = nodes.map { ($0, Double($0.size) * scale) }
        var row: [(DiskNode, Double)] = []
        var area = rect
        var out: [Cell] = []

        func worst(_ r: [(DiskNode, Double)], _ len: Double) -> Double {
            let s = r.reduce(0) { $0 + $1.1 }
            let mx = r.map(\.1).max() ?? 0, mn = r.map(\.1).min() ?? 1
            return max(len * len * mx / (s * s), s * s / (len * len * mn))
        }
        func place(_ r: [(DiskNode, Double)]) {
            let s = r.reduce(0) { $0 + $1.1 }
            if area.width >= area.height {
                let cw = s / Double(area.height)
                var y = Double(area.minY)
                for (node, a) in r {
                    let h = a / cw
                    out.append(Cell(node: node, rect: CGRect(x: area.minX, y: y, width: cw, height: h)))
                    y += h
                }
                area = CGRect(x: area.minX + cw, y: area.minY, width: area.width - cw, height: area.height)
            } else {
                let rh = s / Double(area.width)
                var x = Double(area.minX)
                for (node, a) in r {
                    let w = a / rh
                    out.append(Cell(node: node, rect: CGRect(x: x, y: area.minY, width: w, height: rh)))
                    x += w
                }
                area = CGRect(x: area.minX, y: area.minY + rh, width: area.width, height: area.height - rh)
            }
        }
        while !rest.isEmpty {
            let len = Double(min(area.width, area.height))
            if row.isEmpty || worst(row + [rest[0]], len) <= worst(row, len) {
                row.append(rest.removeFirst())
            } else {
                place(row)
                row = []
            }
        }
        if !row.isEmpty { place(row) }
        return out
    }
}

private struct TreemapCanvas: View {
    let node: DiskNode
    let size: CGSize
    @Binding var hover: String?
    let onDrill: (DiskNode) -> Void

    struct Tile: Identifiable {
        let id: String
        let node: DiskNode
        let parent: DiskNode?
        let rect: CGRect
        let base: Color
        let isFrame: Bool
    }

    private var tiles: [Tile] {
        var result: [Tile] = []
        let cells = Squarify.layout(node.sortedChildren, in: CGRect(origin: .zero, size: size))
        for (i, cell) in cells.enumerated() {
            let n = cell.node, r = cell.rect
            let base = Palette.viz[[2, 0, 1, 3][i % 4]]
            let frame = n.children.count > 1 && !n.isLocked && r.width > 80 && r.height > 60
            result.append(Tile(id: n.name, node: n, parent: nil, rect: r.insetBy(dx: 2, dy: 2), base: base, isFrame: frame))
            if frame {
                let inner = CGRect(x: r.minX + 5, y: r.minY + 25, width: r.width - 10, height: r.height - 30)
                for child in Squarify.layout(n.sortedChildren, in: inner) {
                    result.append(Tile(id: n.name + "/" + child.node.name, node: child.node, parent: n,
                                       rect: child.rect.insetBy(dx: 1.5, dy: 1.5), base: base, isFrame: false))
                }
            }
        }
        return result
    }

    var body: some View {
        let all = tiles
        ZStack(alignment: .topLeading) {
            ForEach(all) { tile in
                TileView(tile: tile, isHovered: hover == tile.id)
                    .frame(width: max(0, tile.rect.width), height: max(0, tile.rect.height))
                    .offset(x: tile.rect.minX, y: tile.rect.minY)
                    .onHover { inside in if inside { hover = tile.id } }
                    .onTapGesture { onDrill(tile.parent ?? tile.node) }
            }
            if let tile = all.first(where: { $0.id == hover }) {
                DiskTooltip(node: tile.node, parent: tile.parent)
                    .offset(x: min(tile.rect.minX + 12, size.width - 190), y: min(tile.rect.minY + (tile.parent == nil ? 24 : tile.rect.height * 0.4), size.height - 80))
                    .allowsHitTesting(false)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    private struct TileView: View {
        let tile: Tile
        let isHovered: Bool

        var body: some View {
            let radius: CGFloat = tile.parent == nil ? 8 : 5
            let fill: Double = tile.isFrame ? 0.22 : tile.parent == nil ? 0.62 : (isHovered ? 0.78 : 0.58)
            ZStack(alignment: .topLeading) {
                if tile.node.isLocked {
                    Hatch(color: Palette.separatorStrong, spacing: 7, lineWidth: 2)
                } else {
                    Palette.backgroundPrimary
                    tile.base.opacity(fill)
                }
                VStack(alignment: .leading, spacing: 0) {
                    if tile.rect.width > 54, tile.rect.height > 22 {
                        Text(tile.node.name).font(.system(size: tile.parent == nil ? 12 : 11.5, weight: .medium)).lineLimit(1)
                            .foregroundStyle(Palette.textPrimary)
                    }
                    if !tile.isFrame, tile.rect.width > 54, tile.rect.height > (tile.parent == nil ? 40 : 36) {
                        Text(ByteFormat.string(tile.node.size)).font(.system(size: 11).monospacedDigit()).foregroundStyle(Palette.textSecondary)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 5)
            }
            .clipShape(RoundedRectangle(cornerRadius: radius))
            .overlay(
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(isHovered ? Palette.textPrimary : tile.node.isLocked ? Palette.separatorStrong : .clear, lineWidth: isHovered ? 1.5 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: radius))
        }
    }
}

// MARK: - Sunburst

private struct SunburstCanvas: View {
    let node: DiskNode
    let size: CGSize
    @Binding var hover: String?
    let onDrill: (DiskNode) -> Void

    struct Arc: Identifiable {
        let id: String
        let node: DiskNode
        let parent: DiskNode?
        let r0: CGFloat, r1: CGFloat
        let a0: Double, a1: Double
        let base: Color
    }

    private var arcs: [Arc] {
        let kids = node.sortedChildren
        let total = Double(kids.reduce(0) { $0 + $1.size })
        guard total > 0 else { return [] }
        let scale = min(size.width, size.height) / 572
        var out: [Arc] = []
        var a = 0.0
        for (i, n) in kids.enumerated() {
            let span = Double(n.size) / total * .pi * 2
            let base = Palette.viz[[2, 0, 1, 3][i % 4]]
            out.append(Arc(id: n.name, node: n, parent: nil, r0: 70 * scale, r1: 170 * scale, a0: a, a1: a + span, base: base))
            var b = a
            for c in n.sortedChildren {
                let s2 = Double(c.size) / total * .pi * 2
                out.append(Arc(id: n.name + "/" + c.name, node: c, parent: n, r0: 174 * scale, r1: 262 * scale, a0: b, a1: b + s2, base: base))
                b += s2
            }
            a += span
        }
        return out
    }

    var body: some View {
        let all = arcs
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        ZStack(alignment: .topLeading) {
            ForEach(all) { arc in
                let hovered = hover == arc.id
                let opacity = arc.parent == nil ? (hovered ? 0.8 : 0.62) : (hovered ? 0.7 : 0.4)
                ZStack {
                    RingSegment(center: center, r0: arc.r0, r1: arc.r1, a0: arc.a0, a1: arc.a1).fill(Palette.backgroundPrimary)
                    RingSegment(center: center, r0: arc.r0, r1: arc.r1, a0: arc.a0, a1: arc.a1)
                        .fill(arc.node.isLocked ? Palette.separatorStrong : arc.base.opacity(opacity))
                    RingSegment(center: center, r0: arc.r0, r1: arc.r1, a0: arc.a0, a1: arc.a1)
                        .stroke(Palette.backgroundPrimary, lineWidth: 1.5)
                }
                .contentShape(RingSegment(center: center, r0: arc.r0, r1: arc.r1, a0: arc.a0, a1: arc.a1))
                .onHover { inside in if inside { hover = arc.id } }
                .onTapGesture { onDrill(arc.parent ?? arc.node) }
            }
            VStack(spacing: 2) {
                Text(ByteFormat.string(node.size)).font(.system(size: 22, weight: .medium).monospacedDigit())
                Text(node.name).font(Typo.caption).foregroundStyle(Palette.textTertiary)
            }
            .position(center)
            .allowsHitTesting(false)
            if let arc = all.first(where: { $0.id == hover }) {
                let mid = (arc.a0 + arc.a1) / 2
                let r = arc.parent == nil ? 120.0 : 230.0
                let x = center.x + CGFloat(r * sin(mid)) * min(size.width, size.height) / 572
                let y = center.y - CGFloat(r * cos(mid)) * min(size.width, size.height) / 572
                DiskTooltip(node: arc.node, parent: arc.parent)
                    .offset(x: min(max(0, x), size.width - 190), y: min(max(0, y), size.height - 80))
                    .allowsHitTesting(false)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }
}

struct RingSegment: Shape {
    let center: CGPoint
    let r0: CGFloat, r1: CGFloat
    let a0: Double, a1: Double

    func path(in rect: CGRect) -> Path {
        // Angles start at 12 o'clock and run clockwise, like the mockup.
        let start = Angle(radians: a0 - .pi / 2), end = Angle(radians: a1 - .pi / 2)
        var p = Path()
        p.addArc(center: center, radius: r1, startAngle: start, endAngle: end, clockwise: false)
        p.addArc(center: center, radius: r0, startAngle: end, endAngle: start, clockwise: true)
        p.closeSubpath()
        return p
    }
}

private struct DiskTooltip: View {
    let node: DiskNode
    let parent: DiskNode?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(node.name).font(Typo.bodyMedium)
            Text("\(ByteFormat.string(node.size)) · \(node.itemCount == 0 ? "no access" : CountFormat.items(node.itemCount))")
                .font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textSecondary)
            Text(hint).font(.system(size: 11.5)).foregroundStyle(Palette.textTertiary)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(minWidth: 170, alignment: .leading)
        .background(Palette.surfaceRaised, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.separatorStrong))
        .shadow(color: .black.opacity(0.4), radius: 14, y: 8)
    }

    private var hint: String {
        if node.isLocked { return "Grant Full Disk Access to see inside" }
        if let note = node.note { return note }
        if !node.children.isEmpty { return "Click to open" }
        if let parent { return "In " + parent.name }
        return "File"
    }
}
