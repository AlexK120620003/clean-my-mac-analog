import AppKit
import CleanCoreKit
import CleanMacKit
import CleanUI
import SwiftUI
import UniformTypeIdentifiers

/// Brief 5.17. Reads the real operation log (operations.jsonl) written by SafeRemover, the
/// Uninstaller's Homebrew path and Maintenance. Numbers and filters: `OperationHistory` (WP-I1).
struct HistoryView: View {
    @Environment(AppModel.self) private var app
    @State private var records: [OperationRecord] = []
    @State private var expanded: Set<UUID> = []
    @State private var module: ModuleID?
    @State private var showDryRuns = true

    private var home: String { app.env.fileSystem.homeDirectory.path }
    private var visible: [OperationRecord] { OperationHistory.filter(records, module: module, includeDryRuns: showDryRuns) }

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader("History", subtitle: "Every cleanup CleanAnalog ran, including dry runs.", meta: meta) {
                Button { load() } label: { Label("Refresh", systemImage: Symbol.rescan) }
                    .buttonStyle(CAButtonStyle(.secondary))
                Button { export() } label: { Label("Export log", systemImage: "square.and.arrow.up") }
                    .buttonStyle(CAButtonStyle(.secondary))
                    .disabled(visible.isEmpty)
            }
            if records.isEmpty {
                EmptyStateView(symbol: Symbol.history, title: "No operations yet",
                               message: "Cleanups, including dry runs, show up here with every path that was touched.")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.l) {
                        totals
                        filterBar
                        if visible.isEmpty {
                            Text("Nothing matches these filters.").font(Typo.body).foregroundStyle(Palette.textTertiary)
                                .frame(maxWidth: .infinity).padding(.vertical, 30)
                        } else {
                            table
                        }
                    }
                    .padding(.horizontal, Space.gutter)
                    .padding(.bottom, Space.gutter)
                }
            }
        }
        .onAppear(perform: load)
        .onChange(of: app.smartScan.lastReport?.succeeded) { load() }
    }

    private var meta: String? {
        guard !records.isEmpty else { return nil }
        let real = records.filter { !$0.dryRun }.count
        return "\(real) \(real == 1 ? "operation" : "operations"), \(records.count - real) dry \(records.count - real == 1 ? "run" : "runs")"
            + (app.env.isDemo ? " · demo data" : "")
    }

    private var filterBar: some View {
        let modules = OperationHistory.modules(in: records)
        let options: [(ModuleID?, String)] = [(nil, "All")] + modules.map { ($0, title(for: $0)) }
        return HStack(spacing: 8) {
            FilterMenu("Module:", options: options, selection: $module)
            SegmentedPill([(true, "With dry runs", nil), (false, "Real cleanups only", nil)], selection: $showDryRuns)
            Spacer()
            Text(CountFormat.grouped(visible.count) + (visible.count == 1 ? " operation" : " operations"))
                .font(Typo.caption).foregroundStyle(Palette.textTertiary)
        }
    }

    private var table: some View {
        VStack(spacing: 0) {
            TableHeader(columns: [Column("When", 150), Column("Module"), Column("Items", 70, .trailing), Column("Freed", 90, .trailing),
                                  Column("Destination", 110), Column("Status", 110)], leadingInset: 14)
            ForEach(visible) { r in
                let open = expanded.contains(r.id)
                HoverRow(minHeight: 40) {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Palette.textTertiary).frame(width: 14)
                    Text(r.date.formatted(date: .abbreviated, time: .shortened)).font(Typo.caption).foregroundStyle(Palette.textSecondary).frame(width: 150, alignment: .leading)
                    Label(title(for: r.module), systemImage: Symbol.module(r.module)).labelStyle(TightLabelStyle()).frame(maxWidth: .infinity, alignment: .leading)
                    Text("\(r.succeededCount)").monospacedDigit().frame(width: 70, alignment: .trailing)
                    Text(freedText(r)).monospacedDigit()
                        .foregroundStyle(r.dryRun ? Palette.textTertiary : Palette.textPrimary)
                        .frame(width: 90, alignment: .trailing)
                        .help(freedHelp(r))
                    Text(OperationHistory.destination(r)).font(Typo.caption)
                        .foregroundStyle(r.mode == .delete && !r.dryRun ? Palette.riskReview : Palette.textSecondary).frame(width: 110, alignment: .leading)
                    status(r).frame(width: 110, alignment: .leading)
                }
                .font(Typo.body)
                .contentShape(Rectangle())
                .onTapGesture { if open { expanded.remove(r.id) } else { expanded.insert(r.id) } }
                if open { details(r) }
            }
        }
        .background(Palette.surfaceCard, in: RoundedRectangle(cornerRadius: Radius.card))
        .clipShape(RoundedRectangle(cornerRadius: Radius.card))
    }

    private func details(_ r: OperationRecord) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if r.paths.isEmpty && r.failures.isEmpty {
                Text("No paths recorded.").font(Typo.caption).foregroundStyle(Palette.textTertiary)
            }
            ForEach(r.paths.prefix(50), id: \.self) { path in
                Text(PathFormat.abbreviated(path, home: home)).font(Typo.monoSmall).foregroundStyle(Palette.textSecondary)
                    .textSelection(.enabled)
                    .contextMenu {
                        if r.module != .maintenance {
                            Button("Reveal in Finder") { reveal(path) }
                        }
                        Button("Copy path") { copy(path) }
                    }
            }
            if r.paths.count > 50 { Text("and \(r.paths.count - 50) more").font(Typo.caption).foregroundStyle(Palette.textTertiary) }
            ForEach(r.failures, id: \.self) { f in
                Text("Failed: \(PathFormat.abbreviated(f.path, home: home)), \(f.message)").font(Typo.monoSmall).foregroundStyle(Palette.riskCaution)
                    .textSelection(.enabled)
            }
            if !r.dryRun, r.mode == .trash, r.module != .maintenance, r.succeededCount > 0 {
                LinkButton("Reveal in Trash") { Finder.revealTrash() }.padding(.top, 4)
            }
        }
        .padding(.leading, 46)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.fillTrack.opacity(0.5))
    }

    private func load() {
        records = ((try? app.env.log.readAll()) ?? []).sorted { $0.date > $1.date }
        if let module, !records.contains(where: { $0.module == module }) { self.module = nil }
    }

    private func freedHelp(_ r: OperationRecord) -> String {
        if r.dryRun { return "Would have freed about this much" }
        if r.mode == .trash { return "Moved to the Trash: the space comes back when the Trash is emptied" }
        if let m = r.bytesMeasured, m > 0 { return "Measured on the volume" }
        return "Estimated"
    }

    private func freedText(_ r: OperationRecord) -> String {
        let bytes = OperationHistory.freedBytes(r)
        if r.module == .maintenance && bytes == 0 { return "n/a" }
        return ByteFormat.string(bytes)
    }

    private var totals: some View {
        let t = OperationHistory.totals(records)
        let weeks = t.weekly.map(Double.init)
        let maxWeek = max(weeks.max() ?? 1, 1)
        return HStack(spacing: 12) {
            totalTile("Freed this month", ByteFormat.string(t.thisMonth))
            totalTile("Freed all time", ByteFormat.string(t.allTime),
                      note: t.dryRuns > 0 ? "Dry runs would add about \(ByteFormat.string(t.dryRunBytes))" : nil)
            VStack(alignment: .leading, spacing: 6) {
                Text("Last 8 weeks").font(Typo.caption).foregroundStyle(Palette.textSecondary)
                HStack(alignment: .bottom, spacing: 6) {
                    ForEach(Array(weeks.enumerated()), id: \.offset) { _, v in
                        RoundedRectangle(cornerRadius: 3).fill(v > 0 ? Palette.accent : Palette.fillTrack)
                            .frame(height: max(4, 44 * v / maxWeek))
                    }
                }
                .frame(height: 44)
            }
            .card()
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func totalTile(_ label: String, _ value: String, note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(Typo.caption).foregroundStyle(Palette.textSecondary)
            Text(value).font(Typo.number(24))
            if let note { Text(note).font(Typo.caption).foregroundStyle(Palette.textTertiary) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card()
    }

    private func status(_ r: OperationRecord) -> some View {
        let (text, color): (String, Color) = switch OperationHistory.status(r) {
        case let .failed(n): ("\(n) failed", Palette.riskCaution)
        case let .skipped(n): ("\(n) skipped", Palette.riskReview)
        case .done: ("Done", Palette.riskSafe)
        }
        return HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(Typo.caption)
        }
    }

    private func title(for module: ModuleID) -> String {
        SidebarItem(rawValue: module.rawValue)?.title ?? module.rawValue
    }

    /// Paths in the log are absolute; the demo log uses "~" paths.
    private func reveal(_ path: String) {
        let full = path.hasPrefix("~") ? home + path.dropFirst() : path
        let url = URL(fileURLWithPath: full)
        // Trashed or deleted items are gone: show the closest folder that still exists.
        var target = url
        while !FileManager.default.fileExists(atPath: target.path), target.pathComponents.count > 1 {
            target = target.deletingLastPathComponent()
        }
        Finder.reveal([target])
    }

    private func copy(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "CleanAnalog-history.jsonl"
        panel.allowedContentTypes = [.json, .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let lines = visible.compactMap { try? encoder.encode($0) }.compactMap { String(data: $0, encoding: .utf8) }
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}
