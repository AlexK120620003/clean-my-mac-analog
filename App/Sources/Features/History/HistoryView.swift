import AppKit
import CleanCoreKit
import CleanUI
import SwiftUI
import UniformTypeIdentifiers

/// Brief 5.17. Reads the real operation log (operations.jsonl) written by SafeRemover.
struct HistoryView: View {
    @Environment(AppModel.self) private var app
    @State private var records: [OperationRecord] = []
    @State private var expanded: Set<UUID> = []

    private var home: String { app.env.fileSystem.homeDirectory.path }

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader("History", subtitle: "Every cleanup CleanAnalog ran, including dry runs.") {
                Button { export() } label: { Label("Export log", systemImage: "square.and.arrow.up") }
                    .buttonStyle(CAButtonStyle(.secondary))
                    .disabled(records.isEmpty)
            }
            if records.isEmpty {
                EmptyStateView(symbol: Symbol.history, title: "No operations yet",
                               message: "Cleanups, including dry runs, show up here with every path that was touched.")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.l) {
                        totals
                        VStack(spacing: 0) {
                            TableHeader(columns: [Column("When", 150), Column("Module"), Column("Items", 70, .trailing), Column("Freed", 90, .trailing),
                                                  Column("Destination", 110), Column("Status", 110)], leadingInset: 14)
                            ForEach(records) { r in
                                let open = expanded.contains(r.id)
                                HoverRow(minHeight: 40) {
                                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(Palette.textTertiary).frame(width: 14)
                                    Text(r.date.formatted(date: .abbreviated, time: .shortened)).font(Typo.caption).foregroundStyle(Palette.textSecondary).frame(width: 150, alignment: .leading)
                                    Label(title(for: r.module), systemImage: Symbol.module(r.module)).labelStyle(TightLabelStyle()).frame(maxWidth: .infinity, alignment: .leading)
                                    Text("\(r.succeededCount)").monospacedDigit().frame(width: 70, alignment: .trailing)
                                    Text(ByteFormat.string(r.bytesMeasured ?? r.bytesEstimated)).monospacedDigit().frame(width: 90, alignment: .trailing)
                                    Text(r.dryRun ? "Dry run" : r.mode == .trash ? "Trash" : "Deleted").font(Typo.caption)
                                        .foregroundStyle(r.mode == .delete && !r.dryRun ? Palette.riskReview : Palette.textSecondary).frame(width: 110, alignment: .leading)
                                    status(r).frame(width: 110, alignment: .leading)
                                }
                                .font(Typo.body)
                                .onTapGesture { if open { expanded.remove(r.id) } else { expanded.insert(r.id) } }
                                if open {
                                    VStack(alignment: .leading, spacing: 3) {
                                        ForEach(r.paths.prefix(50), id: \.self) { path in
                                            Text(PathFormat.abbreviated(path, home: home)).font(Typo.monoSmall).foregroundStyle(Palette.textSecondary)
                                        }
                                        if r.paths.count > 50 { Text("and \(r.paths.count - 50) more").font(Typo.caption).foregroundStyle(Palette.textTertiary) }
                                        ForEach(r.failures, id: \.self) { f in
                                            Text("Failed: \(PathFormat.abbreviated(f.path, home: home)), \(f.message)").font(Typo.monoSmall).foregroundStyle(Palette.riskCaution)
                                        }
                                    }
                                    .padding(.leading, 46)
                                    .padding(.vertical, 8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Palette.fillTrack.opacity(0.5))
                                }
                            }
                        }
                        .background(Palette.surfaceCard, in: RoundedRectangle(cornerRadius: Radius.card))
                        .clipShape(RoundedRectangle(cornerRadius: Radius.card))
                    }
                    .padding(.horizontal, Space.gutter)
                    .padding(.bottom, Space.gutter)
                }
            }
        }
        .onAppear(perform: load)
    }

    private func load() {
        records = ((try? app.env.log.readAll()) ?? []).sorted { $0.date > $1.date }
    }

    private var totals: some View {
        let real = records.filter { !$0.dryRun }
        let month = Calendar.current.dateInterval(of: .month, for: Date())
        let thisMonth = real.filter { month?.contains($0.date) ?? false }.reduce(0) { $0 + ($1.bytesMeasured ?? $1.bytesEstimated) }
        let allTime = real.reduce(0) { $0 + ($1.bytesMeasured ?? $1.bytesEstimated) }
        let weeks = (0..<8).reversed().map { w -> Double in
            let start = Date().addingTimeInterval(-Double(w + 1) * 7 * 86_400), end = Date().addingTimeInterval(-Double(w) * 7 * 86_400)
            return Double(real.filter { $0.date >= start && $0.date < end }.reduce(0) { $0 + ($1.bytesMeasured ?? $1.bytesEstimated) })
        }
        let maxWeek = max(weeks.max() ?? 1, 1)
        return HStack(spacing: 12) {
            totalTile("Freed this month", ByteFormat.string(thisMonth))
            totalTile("Freed all time", ByteFormat.string(allTime))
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

    private func totalTile(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(Typo.caption).foregroundStyle(Palette.textSecondary)
            Text(value).font(Typo.number(24))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card()
    }

    private func status(_ r: OperationRecord) -> some View {
        let (text, color): (String, Color) = r.failedCount > 0 ? ("\(r.failedCount) failed", Palette.riskCaution)
            : r.skippedCount > 0 ? ("\(r.skippedCount) skipped", Palette.riskReview) : ("Done", Palette.riskSafe)
        return HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(Typo.caption)
        }
    }

    private func title(for module: ModuleID) -> String {
        SidebarItem(rawValue: module.rawValue)?.title ?? module.rawValue
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "CleanAnalog-history.jsonl"
        panel.allowedContentTypes = [.json, .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let lines = records.compactMap { try? encoder.encode($0) }.compactMap { String(data: $0, encoding: .utf8) }
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}
