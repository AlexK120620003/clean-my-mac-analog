import CleanCoreKit
import SwiftUI

// MARK: - Module header

/// Title, one-line description, meta text (last scan) and actions. Padding 22/28/18 per mockups.
public struct ModuleHeader<Trailing: View>: View {
    let title: String
    let subtitle: String
    let meta: String?
    let trailing: Trailing

    public init(_ title: String, subtitle: String, meta: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.meta = meta
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(alignment: .bottom, spacing: Space.m) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Typo.title2).tracking(-0.3).foregroundStyle(Palette.textPrimary)
                Text(subtitle).font(Typo.body).foregroundStyle(Palette.textSecondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let meta {
                Text(meta).font(Typo.caption).foregroundStyle(Palette.textTertiary)
            }
            trailing
        }
        .padding(.horizontal, Space.gutter)
        .padding(.top, 22)
        .padding(.bottom, 16)
    }
}

public extension ModuleHeader where Trailing == EmptyView {
    init(_ title: String, subtitle: String, meta: String? = nil) {
        self.init(title, subtitle: subtitle, meta: meta) { EmptyView() }
    }
}

// MARK: - Card

public struct CardModifier: ViewModifier {
    let radius: CGFloat
    let padding: CGFloat

    public func body(content: Content) -> some View {
        content
            .padding(padding)
            .tideSurface(radius: radius)
    }
}

public extension View {
    /// Tide card surface: card fill, faint edge, soft drop in light. Use in place of a bare
    /// `.background(Palette.surfaceCard, in: RoundedRectangle(...))`.
    func tideSurface(radius: CGFloat = Radius.card, fill: Color = Palette.surfaceCard) -> some View {
        background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(fill)
                .shadow(color: Palette.cardShadow, radius: 10, y: 3)
        )
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Palette.cardEdge))
        .revealOnAppear()
    }

    /// Surface-filled card. Radius 12 for cards, 14 for hero sections.
    func card(radius: CGFloat = Radius.card, padding: CGFloat = Space.m) -> some View {
        modifier(CardModifier(radius: radius, padding: padding))
    }

    /// Hairline on the bottom edge, like the design's `inset 0 -1px 0 var(--line)`.
    func bottomHairline(_ color: Color = Palette.separator) -> some View {
        overlay(alignment: .bottom) { Rectangle().fill(color).frame(height: 1) }
    }

    func topHairline(_ color: Color = Palette.separator) -> some View {
        overlay(alignment: .top) { Rectangle().fill(color).frame(height: 1) }
    }

    func trailingHairline(_ color: Color = Palette.separator) -> some View {
        overlay(alignment: .trailing) { Rectangle().fill(color).frame(width: 1) }
    }

    func leadingHairline(_ color: Color = Palette.separator) -> some View {
        overlay(alignment: .leading) { Rectangle().fill(color).frame(width: 1) }
    }
}

/// Small rounded icon tile (26 pt in cards, 40 pt in heroes and dialogs).
public struct IconTile: View {
    let symbol: String
    let size: CGFloat
    let tint: Color
    let background: Color

    public init(_ symbol: String, size: CGFloat = 26, tint: Color = Palette.accentText, background: Color = Palette.accentSoft) {
        self.symbol = symbol
        self.size = size
        self.tint = tint
        self.background = background
    }

    public var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.55))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(background, in: RoundedRectangle(cornerRadius: size >= 40 ? Radius.callout : 8, style: .continuous))
    }
}

/// Uppercase section label with an optional status dot ("● LIVE HEALTH").
public struct SectionLabel: View {
    let title: String
    let dot: Color?

    public init(_ title: String, dot: Color? = nil) {
        self.title = title
        self.dot = dot
    }

    public var body: some View {
        HStack(spacing: 6) {
            if let dot { Circle().fill(dot).frame(width: 6, height: 6) }
            Text(title.uppercased()).font(Typo.caption2).tracking(0.8).foregroundStyle(Palette.textSecondary)
        }
    }
}

// MARK: - Callouts

/// Inline banner shown when Full Disk Access is missing (review tint, lock icon).
public struct PermissionCallout: View {
    let title: String
    let message: String
    let buttonTitle: String
    let action: () -> Void

    public init(
        title: String = "Full Disk Access is off.",
        message: String,
        buttonTitle: String = "Open System Settings",
        action: @escaping () -> Void
    ) {
        self.title = title
        self.message = message
        self.buttonTitle = buttonTitle
        self.action = action
    }

    public var body: some View {
        HStack(spacing: Space.s) {
            Image(systemName: "lock").font(.system(size: 16)).foregroundStyle(Palette.riskReview)
            (Text(title).fontWeight(.medium).foregroundColor(Palette.textPrimary) + Text(" ") + Text(message).foregroundColor(Palette.textSecondary))
                .font(Typo.body)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(buttonTitle, action: action)
                .buttonStyle(SurfaceButtonStyle())
        }
        .padding(.vertical, 10)
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .background(Palette.riskReviewSoft, in: RoundedRectangle(cornerRadius: Radius.callout))
    }
}

/// Neutral informational banner ("This is an audit, not an antivirus").
public struct InfoCallout: View {
    let symbol: String
    let text: String
    let tint: Color
    let background: Color

    public init(_ text: String, symbol: String = "info.circle", tint: Color = Palette.textSecondary, background: Color = Palette.fillTrack) {
        self.text = text
        self.symbol = symbol
        self.tint = tint
        self.background = background
    }

    public var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(tint).padding(.top, 1)
            Text(text).font(Typo.callout).foregroundStyle(Palette.textSecondary).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(background, in: RoundedRectangle(cornerRadius: Radius.callout))
    }
}

/// Button that sits on a tinted callout (surface fill + hairline).
public struct SurfaceButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(Palette.textPrimary)
            .padding(.horizontal, 14)
            .frame(height: 30)
            .background(configuration.isPressed ? Palette.surfaceRaised : Palette.surfaceCard, in: Capsule())
            .overlay(Capsule().strokeBorder(Palette.separatorStrong))
    }
}

// MARK: - Empty and error states

public struct EmptyStateView: View {
    let symbol: String
    let title: String
    let message: String
    let actionTitle: String?
    let action: (() -> Void)?

    public init(symbol: String = Symbol.checkCircle, title: String = "Nothing to clean here", message: String, actionTitle: String? = nil, action: (() -> Void)? = nil) {
        self.symbol = symbol
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.action = action
    }

    public var body: some View {
        VStack(spacing: Space.s) {
            IconTile(symbol, size: 48, tint: Palette.riskSafe, background: Palette.riskSafeSoft)
            Text(title).font(Typo.headline).foregroundStyle(Palette.textPrimary)
            Text(message).font(Typo.body).foregroundStyle(Palette.textSecondary).multilineTextAlignment(.center).frame(maxWidth: 360)
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(CAButtonStyle(.secondary)).padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

public struct ErrorStateView: View {
    let title: String
    let message: String
    let retry: (() -> Void)?

    public init(title: String = "Something went wrong", message: String, retry: (() -> Void)? = nil) {
        self.title = title
        self.message = message
        self.retry = retry
    }

    public var body: some View {
        VStack(spacing: Space.s) {
            IconTile(Symbol.riskCaution, size: 48, tint: Palette.riskCaution, background: Palette.riskCautionSoft)
            Text(title).font(Typo.headline).foregroundStyle(Palette.textPrimary)
            Text(message).font(Typo.body).foregroundStyle(Palette.textSecondary).multilineTextAlignment(.center).frame(maxWidth: 380)
            if let retry {
                Button("Try again", action: retry).buttonStyle(CAButtonStyle(.secondary)).padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Toast

/// Bottom-center toast with Undo, floating above the sticky footer.
public struct ToastView: View {
    let message: String
    let undo: (() -> Void)?
    let secondaryTitle: String?
    let secondary: (() -> Void)?

    public init(_ message: String, undo: (() -> Void)? = nil, secondaryTitle: String? = nil, secondary: (() -> Void)? = nil) {
        self.message = message
        self.undo = undo
        self.secondaryTitle = secondaryTitle
        self.secondary = secondary
    }

    public var body: some View {
        HStack(spacing: 14) {
            Image(systemName: Symbol.checkCircleFill).font(.system(size: 16)).foregroundStyle(Palette.riskSafe)
            Text(message).font(Typo.body).foregroundStyle(Palette.textPrimary).lineLimit(1)
            if let undo {
                Button("Undo", action: undo).buttonStyle(CAButtonStyle(.primary, size: .small))
            }
            if let secondaryTitle, let secondary {
                Button(secondaryTitle, action: secondary).buttonStyle(CAButtonStyle(.secondary, size: .small))
            }
        }
        .padding(.vertical, 10)
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .background(Palette.surfaceCard, in: Capsule())
        .overlay(Capsule().strokeBorder(Palette.cardEdge))
        .shadow(color: .black.opacity(0.22), radius: 20, y: 10)
    }
}

// MARK: - Dialog

/// Modal card over a scrim, 460 pt wide, radius 14 (design 1e).
public struct DialogCard<Content: View>: View {
    let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        ZStack {
            Palette.scrim.ignoresSafeArea()
            VStack(alignment: .leading, spacing: Space.m) { content }
                .padding(22)
                .frame(width: 460)
                .background(Palette.surfaceCard, in: RoundedRectangle(cornerRadius: Radius.hero, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Radius.hero, style: .continuous).strokeBorder(Palette.cardEdge))
                .shadow(color: .black.opacity(0.3), radius: 30, y: 16)
        }
    }
}

// MARK: - Toggle row

public struct ToggleRow: View {
    let symbol: String?
    let title: String
    let detail: String?
    @Binding var isOn: Bool

    public init(_ title: String, detail: String? = nil, symbol: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self._isOn = isOn
    }

    public var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: 10) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 15)).foregroundStyle(Palette.textSecondary).frame(width: 20)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(Typo.body).foregroundStyle(Palette.textPrimary)
                    if let detail { Text(detail).font(Typo.caption).foregroundStyle(Palette.textTertiary) }
                }
            }
        }
        .toggleStyle(CAToggleStyle())
        .padding(.vertical, 8)
    }
}

// MARK: - Footer

/// Sticky footer of a review screen: selection summary on the left, actions on the right. 60 pt.
public struct SelectionFooter<Actions: View>: View {
    let summary: Text
    let note: String
    let noteSymbol: String
    let actions: Actions

    public init(summary: Text, note: String, noteSymbol: String = Symbol.trash, @ViewBuilder actions: () -> Actions) {
        self.summary = summary
        self.note = note
        self.noteSymbol = noteSymbol
        self.actions = actions()
    }

    public var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 1) {
                summary.font(Typo.body.monospacedDigit()).foregroundStyle(Palette.textPrimary)
                HStack(spacing: 5) {
                    Image(systemName: noteSymbol)
                    Text(note)
                }
                .font(Typo.caption)
                .foregroundStyle(Palette.textTertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            actions
        }
        .padding(.leading, Space.gutter)
        .padding(.trailing, Space.l)
        .frame(height: 60)
        .background(Palette.backgroundSidebar)
        .topHairline()
    }
}

// MARK: - Content column

public extension EnvironmentValues {
    /// True when the window has no sidebar (tabs or dock navigation): page columns with a
    /// maximum width (Settings, forms) sit in the middle instead of against the left edge.
    @Entry var centersContentColumn = false
}

/// Places a width-limited column on the left or, without a sidebar, in the middle of the page.
public struct ContentColumnModifier: ViewModifier {
    @Environment(\.centersContentColumn) private var centered

    public func body(content: Content) -> some View {
        content.frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
    }
}

public extension View {
    /// Use on a column that already has a `maxWidth`, in place of `.frame(maxWidth: .infinity, alignment: .leading)`.
    func contentColumn() -> some View {
        modifier(ContentColumnModifier())
    }
}
