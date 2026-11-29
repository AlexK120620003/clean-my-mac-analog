import CleanCoreKit
import CleanUI
import SwiftUI

/// Column spec for simple list tables: title, width (nil = flexible), alignment.
struct Column {
    let title: String
    let width: CGFloat?
    let alignment: Alignment

    init(_ title: String, _ width: CGFloat? = nil, _ alignment: Alignment = .leading) {
        self.title = title
        self.width = width
        self.alignment = alignment
    }
}

/// 28 pt table header with caption2 labels and a bottom hairline (design 1d).
struct TableHeader: View {
    let columns: [Column]
    var leadingInset: CGFloat = 0

    var body: some View {
        HStack(spacing: 12) {
            if leadingInset > 0 { Color.clear.frame(width: leadingInset) }
            ForEach(Array(columns.enumerated()), id: \.offset) { _, c in
                if let w = c.width {
                    Text(c.title).frame(width: w, alignment: c.alignment)
                } else {
                    Text(c.title).frame(maxWidth: .infinity, alignment: c.alignment)
                }
            }
        }
        .font(Typo.caption2)
        .foregroundStyle(Palette.textTertiary)
        .padding(.horizontal, Space.l)
        .frame(height: 28)
        .bottomHairline()
    }
}

/// Row with hover tint and bottom hairline.
struct HoverRow<Content: View>: View {
    var minHeight: CGFloat = 44
    var selected = false
    @ViewBuilder let content: () -> Content
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) { content() }
            .padding(.horizontal, Space.l)
            .padding(.vertical, 6)
            .frame(minHeight: minHeight)
            .background(selected ? Palette.accentSoft : hovering ? Palette.fillTrack : .clear)
            .bottomHairline()
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// Small neutral tag ("Homebrew", "admin", "Broken").
struct Tag: View {
    let text: String
    var symbol: String?
    var tint: Color = Palette.textSecondary
    var background: Color = Palette.fillTrack

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).font(.system(size: 9, weight: .semibold)) }
            Text(text)
        }
        .font(Typo.caption2)
        .foregroundStyle(tint)
        .padding(.horizontal, 7)
        .frame(height: 20)
        .background(background, in: RoundedRectangle(cornerRadius: Radius.row))
        .fixedSize()
    }
}

struct AdminTag: View {
    var body: some View {
        Tag(text: "Requires admin", symbol: "lock", tint: Palette.riskReview, background: Palette.riskReviewSoft)
    }
}

/// Signature status used by Startup Items and Security.
struct SignatureLabel: View {
    let signature: SampleData.Signature

    var body: some View {
        let (symbol, color): (String, Color) = switch signature {
        case .notarized: ("checkmark.seal", Palette.riskSafe)
        case .signed: ("checkmark", Palette.textSecondary)
        case .unsigned: ("exclamationmark.triangle", Palette.riskCaution)
        }
        Label(signature.rawValue, systemImage: symbol)
            .labelStyle(TightLabelStyle())
            .font(Typo.caption)
            .foregroundStyle(color)
    }
}

/// Section title inside a page ("Login Items", "Browsers").
struct PageSectionTitle: View {
    let title: String
    var detail: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(Typo.headline)
            if let detail { Text(detail).font(Typo.caption).foregroundStyle(Palette.textTertiary) }
            Spacer()
        }
    }
}

/// Toast for actions that their work package has not wired up yet.
@MainActor
func notWiredYet(_ app: AppModel, _ wp: String) {
    app.showToast("Sample data: this action arrives with \(wp). Nothing changed.")
}

extension SampleData.AppSource {
    var tagColor: Color {
        switch self {
        case .homebrew: Palette.riskSafe
        case .appStore: Palette.accentText
        case .direct: Palette.textSecondary
        case .apple: Palette.textTertiary
        }
    }
}
