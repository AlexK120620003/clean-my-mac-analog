import CleanCoreKit
import CleanMacKit
import CleanUI
import SwiftUI

// Privacy (brief 5.14) lives in Features/Privacy (WP8).

/// Brief 5.15. Protection status read from macOS and an audit of everything that runs or
/// loads by itself. Read-only; switches live in System Settings and on the Startup Items screen.
struct SecurityView: View {
    @Environment(AppModel.self) private var app

    private var model: SecurityModel { app.security }

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader("Security", subtitle: "Protection status and everything that persists on this Mac.", meta: meta) {
                if model.isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Button { Task { await model.reload(startup: app.startup) } } label: { Label("Recheck", systemImage: Symbol.rescan) }
                        .buttonStyle(CAButtonStyle(.secondary))
                }
            }
            if !model.hasLoaded {
                ScanProgressPanel(title: "Checking protection and startup items", progress: nil, counters: false)
                    .padding(.horizontal, Space.gutter)
                    .frame(maxHeight: .infinity, alignment: .top)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.l) {
                        InfoCallout("This is an audit, not an antivirus. macOS already runs XProtect; this screen shows what is set up to run and whether it is signed.",
                                    symbol: Symbol.security)
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                            ForEach(model.checks) { protectionTile($0) }
                        }
                        persistence
                    }
                    .padding(.horizontal, Space.gutter)
                    .padding(.bottom, Space.gutter)
                }
            }
        }
        .task(id: app.env.isDemo) { await model.loadIfNeeded(startup: app.startup) }
    }

    private var meta: String? {
        guard let date = model.checkedAt else { return nil }
        let concerns = model.concerns(in: model.entries(startup: app.startup))
        return "Checked \(date.formatted(.relative(presentation: .named))) · "
            + (concerns == 0 ? "nothing needs a look" : "\(concerns) to look at")
            + (app.env.isDemo ? " · demo data" : "")
    }

    // MARK: Protection

    private func protectionTile(_ check: ProtectionCheck) -> some View {
        let (symbol, color): (String, Color) = switch check.state {
        case .on: (Symbol.checkCircleFill, Palette.riskSafe)
        case .off: ("exclamationmark.circle.fill", Palette.riskReview)
        case .unknown: ("questionmark.circle.fill", Palette.textTertiary)
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: symbol).foregroundStyle(color)
                Text(check.kind.title).font(Typo.bodyMedium).lineLimit(1)
            }
            Text(check.detail).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if check.state != .on, let pane = settingsPane(check.kind), !app.env.isDemo {
                LinkButton("Open System Settings") { SystemSettings.open(pane) }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
        .tideSurface(radius: Radius.card)
    }

    private func settingsPane(_ kind: ProtectionKind) -> SystemSettings.Pane? {
        switch kind {
        case .gatekeeper: .gatekeeper
        case .fileVault: .fileVault
        case .firewall: .firewall
        case .securityUpdates: .softwareUpdate
        case .systemIntegrity, .xprotect: nil
        }
    }

    // MARK: Persistence audit

    @ViewBuilder
    private var persistence: some View {
        @Bindable var model = model
        let entries = model.entries(startup: app.startup)
        let concerns = entries.filter(\.needsAttention)
        let visible = model.onlyConcerns ? concerns : entries
        HStack(alignment: .firstTextBaseline) {
            PageSectionTitle(title: "Persistence audit", detail: "Auto-starting items, extensions and profiles")
            SegmentedPill([(false, "All (\(entries.count))", nil), (true, "To look at (\(concerns.count))", nil)], selection: $model.onlyConcerns)
        }
        if !app.startup.btmStatus.isLoaded {
            HStack(spacing: 10) {
                InfoCallout("Login items are not in this list yet: macOS shows them only to an administrator. Unlock them once on the Startup Items screen.",
                            symbol: Symbol.admin)
                Button("Startup Items") { app.selection = .startupItems }
                    .buttonStyle(CAButtonStyle(.secondary))
            }
        }
        if visible.isEmpty {
            InfoCallout(entries.isEmpty ? "Nothing is set up to start by itself." : "Nothing here needs a look: every item is signed and its program exists.",
                        symbol: Symbol.checkCircle)
        } else {
            VStack(spacing: 0) {
                TableHeader(columns: [Column("Item"), Column("Kind", 150), Column("Signature", 160), Column("", 110, .trailing)])
                ForEach(visible) { persistenceRow($0) }
            }
            .tideSurface(radius: Radius.card)
            .clipShape(RoundedRectangle(cornerRadius: Radius.card))
        }
    }

    private func persistenceRow(_ entry: PersistenceEntry) -> some View {
        HoverRow(minHeight: 48) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(entry.name).lineLimit(1)
                    if let concern = entry.concern {
                        Tag(text: concernTitle(entry), symbol: Symbol.riskCaution, tint: Palette.riskCaution, background: Palette.riskCautionSoft)
                            .help(concern)
                    } else if let note = entry.note {
                        Tag(text: note, symbol: "exclamationmark.triangle", tint: Palette.riskReview, background: Palette.riskReviewSoft)
                            .help("Can read and change data on every website you visit.")
                    }
                }
                Text(entry.detail).font(Typo.monoSmall).foregroundStyle(Palette.textTertiary).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(entry.concern.map { "\($0).\n\(entry.detail)" } ?? entry.detail)
            Text(entry.kind.title).font(Typo.caption).foregroundStyle(Palette.textSecondary).frame(width: 150, alignment: .leading)
            Group {
                if let signature = entry.signature {
                    CodeSignatureLabel(signature: signature)
                        .help(entry.developer ?? signature.displayName)
                } else {
                    Text("–").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                        .help("A signature does not apply to this kind of item.")
                }
            }
            .frame(width: 160, alignment: .leading)
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                if model.hashing.contains(entry.id) {
                    ProgressView().controlSize(.small)
                } else if entry.fileURL != nil {
                    Button("Check online") { Task { await model.checkOnline(entry, app: app) } }
                        .buttonStyle(CAButtonStyle(.secondary, size: .small))
                        .help("Opens VirusTotal for the program's SHA-256. Only the hash is sent, never the file.")
                } else if entry.kind == .browserExtension {
                    Button("Browsers") { app.selection = .browsers }
                        .buttonStyle(CAButtonStyle(.secondary, size: .small))
                        .help("Extensions are listed per browser on the Browsers screen.")
                }
            }
            .frame(width: 110, alignment: .trailing)
        }
        .font(Typo.body)
        .contextMenu {
            if let id = entry.startupItemID {
                Button("Show in Startup Items") {
                    app.startup.selectedID = id
                    app.selection = .startupItems
                }
            }
            if let file = entry.fileURL, !app.env.isDemo { Button("Reveal in Finder") { Finder.reveal([file]) } }
            Button("Copy details") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("\(entry.name)\n\(entry.detail)", forType: .string)
            }
        }
    }

    private func concernTitle(_ entry: PersistenceEntry) -> String {
        switch entry.kind {
        case .profile: "Profile"
        case .cronJob: "Cron"
        default:
            entry.signature.map { $0.isSuspicious ? $0.displayName : "Broken" } ?? "Look"
        }
    }
}
