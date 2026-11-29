import CleanCoreKit
import CleanUI
import SwiftUI

/// Brief 5.1: Welcome > Full Disk Access (live status) > Admin actions > Done.
/// Not in the first round of mockups, built from the same Nocturne components.
struct OnboardingView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var step = 0
    @State private var poll: Task<Void, Never>?

    private let steps = ["Welcome", "Full Disk Access", "Admin actions", "Done"]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                ForEach(steps.indices, id: \.self) { i in
                    Capsule().fill(i <= step ? Palette.accent : Palette.fillTrack).frame(height: 4)
                }
            }
            .padding(.bottom, 24)

            Group {
                switch step {
                case 0: welcome
                case 1: fullDiskAccess
                case 2: admin
                default: done
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            HStack {
                if step > 0, step < 3 {
                    Button("Back") { step -= 1 }.buttonStyle(CAButtonStyle(.secondary, size: .large))
                }
                Spacer()
                if step == 1, app.fullDiskAccess != .granted {
                    Button("Skip for now") { step += 1 }.buttonStyle(CAButtonStyle(.plain, size: .large))
                }
                Button(step == 3 ? "Start using CleanAnalog" : "Continue") {
                    if step == 3 {
                        app.settings.onboardingDone = true
                        dismiss()
                    } else {
                        step += 1
                    }
                }
                .buttonStyle(CAButtonStyle(.primaryFilled, size: .large))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(32)
        .frame(width: 620, height: 520)
        .background(Palette.surfaceCard)
        .onAppear(perform: startPolling)
        .onDisappear { poll?.cancel() }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            IconTile("sparkles", size: 48)
            Text("Welcome to CleanAnalog").font(Typo.title2)
            Text("A calm maintenance tool for your Mac: junk cleanup, disk map, app uninstaller, startup items, monitor and more.")
                .font(Typo.body).foregroundStyle(Palette.textSecondary)
            VStack(alignment: .leading, spacing: 10) {
                point(Symbol.checkCircle, "Nothing is deleted without your review.", "Every item shows what it is, how big it is and why it is safe.")
                point(Symbol.trash, "Trash by default.", "Removed items go to the Trash, with Undo, unless you choose otherwise.")
                point("eye", "Dry run is on.", "Until you turn it off in Settings, cleanups only report what they would do.")
            }
            .padding(.top, 6)
        }
    }

    private var fullDiskAccess: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(spacing: Space.s) {
                IconTile("externaldrive.badge.checkmark", size: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Full Disk Access").font(Typo.title2)
                    statusLine
                }
            }
            Text("macOS protects Mail, Safari, the Trash, iOS backups and other apps' containers. Without Full Disk Access these are skipped and shown as \"No access\".")
                .font(Typo.body).foregroundStyle(Palette.textSecondary)
            VStack(alignment: .leading, spacing: 8) {
                numbered(1, "Click Open System Settings.")
                numbered(2, "Turn on CleanAnalog in the Full Disk Access list. Use + if it is missing.")
                numbered(3, "Come back here. The status above turns green on its own.")
            }
            Button("Open System Settings", action: app.openFullDiskAccess).buttonStyle(CAButtonStyle(.primary))
            InfoCallout("Development builds that are not signed with a stable certificate lose this permission after every rebuild. See README.")
        }
    }

    private var statusLine: some View {
        let granted = app.fullDiskAccess == .granted
        return Label(granted ? "Granted" : "Not granted yet", systemImage: granted ? Symbol.checkCircleFill : "circle.dotted")
            .labelStyle(TightLabelStyle())
            .font(Typo.captionMedium)
            .foregroundStyle(granted ? Palette.riskSafe : Palette.riskReview)
    }

    private var admin: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            IconTile("lock", size: 48)
            Text("Some tasks ask for your password").font(Typo.title2)
            Text("System caches, launch daemons and maintenance tasks like thinning Time Machine snapshots need administrator rights. CleanAnalog asks through the standard macOS password prompt, once per task, and only runs a fixed list of commands.")
                .font(Typo.body).foregroundStyle(Palette.textSecondary)
            InfoCallout("Items that need your password are marked with a lock and are never pre-selected.", symbol: "lock", tint: Palette.riskReview, background: Palette.riskReviewSoft)
        }
    }

    private var done: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            IconTile(Symbol.checkCircleFill, size: 48, tint: Palette.riskSafe, background: Palette.riskSafeSoft)
            Text("You are set").font(Typo.title2)
            Text("Start with a Smart Scan on the Overview. You can change permissions, dry run and the menu bar icon in Settings at any time.")
                .font(Typo.body).foregroundStyle(Palette.textSecondary)
        }
    }

    private func point(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(Palette.accentText).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(Typo.bodyMedium)
                Text(detail).font(Typo.caption).foregroundStyle(Palette.textSecondary)
            }
        }
    }

    private func numbered(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(n)").font(Typo.caption2).foregroundStyle(Palette.accentText)
                .frame(width: 18, height: 18).background(Palette.accentSoft, in: Circle())
            Text(text).font(Typo.body)
        }
    }

    /// Live status: re-checks Full Disk Access every 2 seconds while the sheet is open.
    private func startPolling() {
        poll = Task { @MainActor in
            while !Task.isCancelled {
                app.refreshSystemState()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}
