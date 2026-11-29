import CleanCoreKit
import CleanMacKit
import CleanUI
import SwiftUI

/// Brief 5.13. Sample data until WP6 (PrivilegedRunner with a fixed command list).
struct MaintenanceView: View {
    @Environment(AppModel.self) private var app
    @State private var running: String?
    @State private var log: [String] = []

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader("Maintenance", subtitle: "Standard macOS maintenance commands, explained. Run them only when they help.") {
                SampleDataTag()
            }
            HStack(alignment: .top, spacing: Space.l) {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                        ForEach(SampleData.maintenance) { task in card(task) }
                    }
                    .padding(.bottom, Space.gutter)
                }
                if !log.isEmpty { logPanel.frame(width: 300) }
            }
            .padding(.horizontal, Space.gutter)
        }
    }

    private func card(_ task: SampleData.MaintenanceTask) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                IconTile(task.symbol)
                Text(task.title).font(Typo.bodyMedium)
                Spacer()
                if task.recommended { Tag(text: "Recommended", tint: Palette.accentText, background: Palette.accentSoft) }
            }
            Text(task.description).font(Typo.caption).foregroundStyle(Palette.textSecondary)
            (Text("When to use: ").foregroundColor(Palette.textTertiary) + Text(task.whenToUse).foregroundColor(Palette.textSecondary))
                .font(Typo.caption)
            if let note = task.note {
                Text(note).font(.system(size: 11.5)).foregroundStyle(Palette.riskReview)
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                if task.requiresAdmin { AdminTag() }
                Text("Last run: \(task.lastRun)").font(.system(size: 11)).foregroundStyle(Palette.textTertiary)
                Spacer()
                Button(running == task.id ? "Running…" : "Run") { run(task) }
                    .buttonStyle(CAButtonStyle(task.recommended ? .primary : .secondary, size: .small))
                    .disabled(running != nil)
            }
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, minHeight: 168, alignment: .topLeading)
        .background(Palette.surfaceCard, in: RoundedRectangle(cornerRadius: Radius.card))
    }

    private var logPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Output").font(Typo.bodyMedium)
                Spacer()
                Button("Clear") { log = [] }.buttonStyle(CAButtonStyle(.plain, size: .small))
            }
            ScrollView {
                Text(log.joined(separator: "\n"))
                    .font(Typo.monoSmall)
                    .foregroundStyle(Palette.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        }
        .padding(Space.s)
        .background(Palette.backgroundSidebar, in: RoundedRectangle(cornerRadius: Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Radius.card).strokeBorder(Palette.separator))
        .padding(.bottom, Space.gutter)
    }

    /// Simulated run: shows what WP6 will execute. Nothing is executed.
    private func run(_ task: SampleData.MaintenanceTask) {
        running = task.id
        log.append("$ \(task.command)")
        log.append("[sample] Not executed. WP6 runs this through the macOS password prompt.")
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            log.append("Done.\n")
            running = nil
        }
    }
}
