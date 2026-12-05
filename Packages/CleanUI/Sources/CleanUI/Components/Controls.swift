import CleanCoreKit
import SwiftUI

// MARK: - Buttons

/// Tide buttons: capsules. Primary is filled with the sea teal, secondary sits on the card
/// surface with a hairline, destructive is a soft caution tint.
public struct CAButtonStyle: ButtonStyle {
    public enum Kind { case primary, primaryFilled, secondary, destructive, plain }
    public enum Size { case small, regular, large }

    let kind: Kind
    let size: Size
    let fullWidth: Bool

    public init(_ kind: Kind = .secondary, size: Size = .regular, fullWidth: Bool = false) {
        self.kind = kind
        self.size = size
        self.fullWidth = fullWidth
    }

    public func makeBody(configuration: Configuration) -> some View {
        StyledButton(configuration: configuration, kind: kind, size: size, fullWidth: fullWidth)
    }

    private struct StyledButton: View {
        let configuration: ButtonStyleConfiguration
        let kind: Kind
        let size: Size
        let fullWidth: Bool
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var height: CGFloat {
            switch size {
            case .small: 26
            case .regular: 32
            case .large: 38
            }
        }

        var foreground: Color {
            switch kind {
            case .primary, .primaryFilled: Palette.onAccent
            case .secondary, .plain: Palette.textPrimary
            case .destructive: Palette.riskCaution
            }
        }

        var border: Color {
            switch kind {
            case .primary, .primaryFilled, .destructive, .plain: .clear
            case .secondary: Palette.separatorStrong
            }
        }

        var background: Color {
            let pressed = configuration.isPressed
            switch kind {
            case .primary, .primaryFilled:
                return pressed ? Palette.accentPressed : hovering ? Palette.accentFill.opacity(0.9) : Palette.accentFill
            case .secondary:
                return pressed ? Palette.surfaceRaised : hovering ? Palette.surfaceRaised : Palette.surfaceCard
            case .destructive:
                return pressed ? Palette.riskCaution.opacity(0.25) : hovering ? Palette.riskCaution.opacity(0.18) : Palette.riskCautionSoft
            case .plain:
                return pressed ? Palette.separatorStrong : hovering ? Palette.fillTrack : .clear
            }
        }

        var body: some View {
            configuration.label
                .font(.system(size: size == .small ? 12 : size == .large ? 14 : 13, weight: .semibold))
                .labelStyle(TightLabelStyle())
                .foregroundStyle(foreground)
                .padding(.horizontal, size == .small ? 12 : size == .large ? 20 : 16)
                .frame(height: height)
                .frame(maxWidth: fullWidth ? .infinity : nil)
                .background(background, in: Capsule())
                .overlay(Capsule().strokeBorder(border, lineWidth: 1))
                .contentShape(Rectangle())
                .opacity(isEnabled ? 1 : 0.45)
                .onHover { hovering = $0 }
        }
    }
}

public struct TightLabelStyle: LabelStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon
            configuration.title
        }
    }
}

/// Text-like accent link ("Review →").
public struct LinkButton: View {
    let title: String
    let action: () -> Void

    public init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: Symbol.arrowRight).font(.system(size: 10, weight: .semibold))
            }
            .font(Typo.captionMedium)
            .foregroundStyle(Palette.accentText)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Checkbox

public enum CheckState: Sendable {
    case off, on, mixed

    public init(selected: Int, total: Int) {
        self = selected == 0 ? .off : selected == total ? .on : .mixed
    }
}

/// 15 pt checkbox: filled accent when on or mixed, hairline when off.
public struct CACheckbox: View {
    let state: CheckState
    let action: () -> Void
    @State private var hovering = false

    public init(_ state: CheckState, action: @escaping () -> Void) {
        self.state = state
        self.action = action
    }

    public init(isOn: Bool, action: @escaping () -> Void) {
        self.init(isOn ? .on : .off, action: action)
    }

    public var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 5)
                    .fill(state == .off ? Color.clear : Palette.accentFill)
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(state == .off ? (hovering ? Palette.accent : Palette.textTertiary) : Palette.accentFill, lineWidth: 1.2)
                if state != .off {
                    Image(systemName: state == .on ? "checkmark" : "minus")
                        .font(.system(size: 9, weight: .heavy))
                        .foregroundStyle(Palette.onAccent)
                }
            }
            .frame(width: 16, height: 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(state == .on ? "Selected" : state == .mixed ? "Partly selected" : "Not selected")
    }
}

// MARK: - Toggle

/// 34 x 20 toggle switch in the accent color.
public struct CAToggleStyle: ToggleStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: Space.xs) {
            configuration.label
            Spacer(minLength: 0)
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule().fill(configuration.isOn ? Palette.accentFill : Palette.separatorStrong)
                Circle()
                    .fill(Color.white)
                    .padding(2)
                    .shadow(color: .black.opacity(0.15), radius: 1, y: 0.5)
            }
            .frame(width: 34, height: 20)
            .animation(.easeOut(duration: 0.15), value: configuration.isOn)
            .onTapGesture { configuration.isOn.toggle() }
        }
    }
}

// MARK: - Risk badge

public struct RiskBadge: View {
    let risk: Risk

    public init(_ risk: Risk) {
        self.risk = risk
    }

    public static func symbol(_ risk: Risk) -> String {
        switch risk {
        case .safe: Symbol.riskSafe
        case .review: Symbol.riskReview
        case .caution: Symbol.riskCaution
        }
    }

    public static func color(_ risk: Risk) -> Color {
        switch risk {
        case .safe: Palette.riskSafe
        case .review: Palette.riskReview
        case .caution: Palette.riskCaution
        }
    }

    public static func softColor(_ risk: Risk) -> Color {
        switch risk {
        case .safe: Palette.riskSafeSoft
        case .review: Palette.riskReviewSoft
        case .caution: Palette.riskCautionSoft
        }
    }

    public static func label(_ risk: Risk) -> String {
        switch risk {
        case .safe: "Safe"
        case .review: "Review"
        case .caution: "Caution"
        }
    }

    public var body: some View {
        HStack(spacing: 4) {
            Image(systemName: Self.symbol(risk)).font(.system(size: 9, weight: .bold))
            Text(Self.label(risk))
        }
        .font(Typo.caption2)
        .foregroundStyle(Self.color(risk))
        .padding(.horizontal, 9)
        .frame(height: 22)
        .background(Self.softColor(risk), in: Capsule())
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Risk: \(Self.label(risk))")
    }
}

// MARK: - Segmented pill

/// Two or three options in a track ("Treemap | Sunburst", "Downloads | Installers").
public struct SegmentedPill<Value: Hashable>: View {
    let options: [(Value, String, String?)]
    @Binding var selection: Value
    @Namespace private var pill

    public init(_ options: [(Value, String, String?)], selection: Binding<Value>) {
        self.options = options
        self._selection = selection
    }

    public var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, title, symbol in
                let on = value == selection
                Button {
                    withAnimation(Motion.highlight) { selection = value }
                } label: {
                    HStack(spacing: 5) {
                        if let symbol { Image(systemName: symbol) }
                        Text(title)
                    }
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(on ? Palette.accentText : Palette.textSecondary)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background {
                        if on {
                            Capsule().fill(Palette.surfaceCard)
                                .shadow(color: Palette.cardShadow, radius: 3, y: 1)
                                .matchedGeometryEffect(id: "pill", in: pill)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Palette.fillTrack, in: Capsule())
    }
}

// MARK: - Search field

public struct FilterField: View {
    let placeholder: String
    @Binding var text: String

    public init(_ placeholder: String = "Filter", text: Binding<String>) {
        self.placeholder = placeholder
        self._text = text
    }

    public var body: some View {
        HStack(spacing: 6) {
            Image(systemName: Symbol.search).foregroundStyle(Palette.textTertiary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(Typo.caption)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.textTertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 11)
        .frame(height: 28)
        .background(Palette.fillTrack, in: Capsule())
    }
}

/// Menu-style filter chip used in filter bars ("Size: 100 MB+").
public struct FilterMenu<Value: Hashable>: View {
    let label: String
    let options: [(Value, String)]
    @Binding var selection: Value

    public init(_ label: String, options: [(Value, String)], selection: Binding<Value>) {
        self.label = label
        self.options = options
        self._selection = selection
    }

    public var body: some View {
        Menu {
            ForEach(options, id: \.0) { value, title in
                Button {
                    selection = value
                } label: {
                    if value == selection { Label(title, systemImage: "checkmark") } else { Text(title) }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(label).foregroundStyle(Palette.textTertiary)
                Text(options.first { $0.0 == selection }?.1 ?? "").foregroundStyle(Palette.textPrimary)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.textTertiary)
            }
            .font(Typo.caption)
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background(Palette.fillTrack, in: Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

// MARK: - Accessible rows

public extension View {
    /// A tappable row that VoiceOver reads as one button and the keyboard can reach
    /// (Tab to focus, Space or Return to act).
    func accessibleRow(isSelected: Bool = false, action: @escaping () -> Void) -> some View {
        modifier(AccessibleRow(isSelected: isSelected, action: action))
    }
}

private struct AccessibleRow: ViewModifier {
    let isSelected: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        content
            .focusable()
            .onKeyPress(keys: [.space, .return]) { _ in
                action()
                return .handled
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, action)
    }
}
