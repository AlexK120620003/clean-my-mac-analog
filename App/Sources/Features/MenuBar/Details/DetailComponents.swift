import CleanCoreKit
import CleanUI
import SwiftUI

// Building blocks shared by the seven menu bar detail panels (Disk, Memory, CPU, Battery,
// Network, Connected Devices, Health). Mockup "CA Panel": header, hero, two info cards,
// a short list, footer link; 16 pt padding.

/// Tone of a header pill. Always shown with an icon and a word, never color alone.
enum PillTone {
    case safe, review, caution, neutral

    var foreground: Color {
        switch self {
        case .safe: Palette.riskSafe
        case .review: Palette.riskReview
        case .caution: Palette.riskCaution
        case .neutral: Palette.textSecondary
        }
    }

    var background: Color {
        switch self {
        case .safe: Palette.riskSafeSoft
        case .review: Palette.riskReviewSoft
        case .caution: Palette.riskCautionSoft
        case .neutral: Palette.fillTrack
        }
    }
}

struct PanelPill: View {
    let text: String
    let symbol: String
    let tone: PillTone

    var body: some View {
        Label(text, systemImage: symbol)
            .labelStyle(TightLabelStyle())
            .font(Typo.caption2)
            .foregroundStyle(tone.foreground)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(tone.background, in: RoundedRectangle(cornerRadius: Radius.row))
            .lineLimit(1)
            .fixedSize()
    }
}

/// Header, scrollable body and the "Open in CleanAnalog" footer link of every panel.
struct PanelScaffold<Content: View>: View {
    @Environment(MenuBarDetailModel.self) private var details
    let panel: DetailPanel
    let title: String
    let subtitle: String
    var pill: PanelPill?
    var back: (() -> Void)?
    var headerAction: (title: String, action: () -> Void)?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                if let back {
                    Button(action: back) {
                        Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Palette.textSecondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Back to CleanAnalog")
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Typo.headline).foregroundStyle(Palette.textPrimary).lineLimit(1)
                    Text(subtitle).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
                    if let headerAction {
                        Button(headerAction.title, action: headerAction.action)
                            .buttonStyle(.plain).font(Typo.captionMedium).foregroundStyle(Palette.accentText)
                            .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let pill { pill }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 12)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    content()
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.never)

            if let notice = details.notice {
                Text(notice)
                    .font(Typo.caption).foregroundStyle(Palette.textSecondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Palette.fillTrack)
                    .transition(.opacity)
            }

            Button { details.open(panel.screen) } label: {
                HStack(spacing: 4) {
                    Text(panel.footerTitle)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                }
                .font(Typo.captionMedium)
                .foregroundStyle(Palette.accentText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .frame(height: 40)
            .topHairline()
        }
    }
}

/// Small card with an icon, a label, a big value on the right, plain explanation and an
/// optional text action. Two of them sit side by side under the hero.
struct InfoCard<Accessory: View>: View {
    let symbol: String
    let label: String
    let value: String
    let text: String
    var valueColor: Color = Palette.textPrimary
    var action: (title: String, run: () -> Void)?
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(Palette.textSecondary)
                Text(label).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
                Spacer(minLength: 4)
                Text(value).font(Typo.number(14)).foregroundStyle(valueColor).lineLimit(1)
            }
            accessory()
            Text(text).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let action {
                Spacer(minLength: 0)
                Button(action.title, action: action.run)
                    .buttonStyle(CAButtonStyle(.secondary, size: .small))
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.fillTrack, in: RoundedRectangle(cornerRadius: Radius.callout))
        .accessibilityElement(children: .contain)
    }
}

extension InfoCard where Accessory == EmptyView {
    init(symbol: String, label: String, value: String, text: String, valueColor: Color = Palette.textPrimary,
         action: (title: String, run: () -> Void)? = nil) {
        self.init(symbol: symbol, label: label, value: value, text: text, valueColor: valueColor, action: action) { EmptyView() }
    }
}

/// Legend line next to a ring: swatch, name, value.
struct LegendRow: View {
    let color: Color
    let name: String
    let value: String
    var faded = false

    var body: some View {
        HStack(spacing: 7) {
            RoundedRectangle(cornerRadius: 2).fill(color.opacity(faded ? 0.45 : 1)).frame(width: 8, height: 8)
            Text(name).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
            Spacer(minLength: 4)
            Text(value).font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textPrimary).lineLimit(1)
        }
    }
}

/// Top consumer row: icon, name, value; Quit on hover or click, with an inline confirmation.
/// System processes show a lock instead of Quit.
struct ConsumerRow: View {
    @Environment(AppModel.self) private var app
    @Environment(MenuBarDetailModel.self) private var details
    let process: ProcessEntry?
    let name: String
    let value: String
    @State private var hovering = false

    var body: some View {
        let refusal = process.flatMap { app.stats.canTerminate($0) }
        let confirming = process != nil && details.confirmQuitPID == process?.pid
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                icon.frame(width: 16, height: 16)
                Text(name).font(Typo.callout).foregroundStyle(Palette.textPrimary).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 6)
                Text(value).font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textSecondary).lineLimit(1)
                if refusal != nil {
                    Image(systemName: "lock").font(.system(size: 10)).foregroundStyle(Palette.textTertiary)
                        .frame(width: 40)
                        .help(refusal?.description ?? "")
                        .accessibilityLabel("System process, cannot be quit")
                } else if hovering && !confirming, let process {
                    Button("Quit") { details.confirmQuitPID = process.pid }
                        .buttonStyle(CAButtonStyle(.secondary, size: .small))
                        .frame(width: 40)
                } else {
                    Color.clear.frame(width: 40, height: 1)
                }
            }
            .padding(.horizontal, 4)
            .frame(height: 28)
            .background(hovering || confirming ? Palette.fillTrack : .clear, in: RoundedRectangle(cornerRadius: Radius.row))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture {
                guard let process, refusal == nil else { return }
                details.confirmQuitPID = confirming ? nil : process.pid
            }
            .contextMenu {
                if let process, refusal == nil {
                    Button("Quit \(process.name)…") { details.confirmQuitPID = process.pid }
                }
            }

            if confirming, let process {
                HStack(spacing: 8) {
                    Text("Quit \(process.name)? Unsaved work may be lost; most apps ask first.")
                        .font(Typo.caption).foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Cancel") { details.confirmQuitPID = nil }
                        .buttonStyle(CAButtonStyle(.plain, size: .small))
                    Button("Quit") { details.quit(process) }
                        .buttonStyle(CAButtonStyle(.destructive, size: .small))
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
            }
        }
    }

    @ViewBuilder private var icon: some View {
        if let process, let image = app.stats.icon(for: process) {
            Image(nsImage: image).resizable().interpolation(.high)
        } else {
            Image(systemName: process?.isOwnedByCurrentUser == false ? "gearshape.fill" : "terminal")
                .font(.system(size: 11)).foregroundStyle(Palette.textTertiary)
        }
    }
}

/// Unavailable, permission-needed and empty states that replace a panel's body.
struct PanelMessage: View {
    let symbol: String
    let title: String
    let message: String
    var buttonTitle: String?
    var action: (() -> Void)?
    var footnote: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 18)).foregroundStyle(Palette.textSecondary)
                .frame(width: 36, height: 36)
                .background(Palette.fillTrack, in: RoundedRectangle(cornerRadius: Radius.callout))
            Text(title).font(Typo.bodyMedium).foregroundStyle(Palette.textPrimary)
            Text(message).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let buttonTitle, let action {
                Button(buttonTitle, action: action).buttonStyle(CAButtonStyle(.primary, size: .small))
            }
            if let footnote {
                Text(footnote).font(Typo.caption).foregroundStyle(Palette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
    }
}

/// Placeholder rows while the first reading arrives.
struct LoadingRows: View {
    var note = "Live values start after the first two-second tick."

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Taking the first sample").font(Typo.bodyMedium).foregroundStyle(Palette.textPrimary)
            }
            Text(note).font(Typo.caption).foregroundStyle(Palette.textSecondary)
            ForEach(0..<3, id: \.self) { _ in
                RoundedRectangle(cornerRadius: Radius.row).fill(Palette.fillTrack).frame(height: 26)
            }
        }
        .padding(.top, 8)
    }
}

/// Inline empty line inside a section ("No external drives connected.").
struct EmptyLine: View {
    let symbol: String
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(Palette.textTertiary)
            Text(text).font(Typo.caption).foregroundStyle(Palette.textTertiary)
        }
        .padding(.vertical, 6)
    }
}

/// External drive or disk image with a used/free bar and an Eject button.
struct VolumeRow: View {
    @Environment(MenuBarDetailModel.self) private var details
    let volume: MountedVolume

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: volume.kind == .diskImage ? "shippingbox" : volume.kind == .network ? "network" : "externaldrive")
                .font(.system(size: 13)).foregroundStyle(Palette.textSecondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(volume.name).font(Typo.callout).foregroundStyle(Palette.textPrimary).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(volume.kind == .diskImage ? "disk image" : "\(ByteFormat.string(volume.availableBytes)) free")
                        .font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textSecondary).lineLimit(1)
                }
                MeterBar(volume.usedFraction, height: 3)
            }
            if volume.isEjectable {
                if details.ejecting == volume.id {
                    ProgressView().controlSize(.mini).frame(width: 24)
                } else {
                    Button { details.eject(volume) } label: {
                        Image(systemName: "eject").font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Palette.textSecondary)
                            .frame(width: 24, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Eject \(volume.name)")
                    .accessibilityLabel("Eject \(volume.name)")
                }
            }
        }
        .frame(minHeight: 34)
    }
}

/// Two cards side by side with equal height.
struct CardPair<Leading: View, Trailing: View>: View {
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            leading()
            trailing()
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
