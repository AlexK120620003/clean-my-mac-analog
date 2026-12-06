import CleanCoreKit
import SwiftUI

// MARK: - Scan progress

/// Scanning state: title, current path in monospace (middle-truncated), counters, bar, Cancel.
public struct ScanProgressPanel<Steps: View>: View {
    let title: String
    let progress: ScanProgress?
    let onCancel: (() -> Void)?
    /// "Items found" and size counters; off for checks that do not count files.
    let counters: Bool
    let steps: Steps

    public init(title: String, progress: ScanProgress?, counters: Bool = true, onCancel: (() -> Void)? = nil, @ViewBuilder steps: () -> Steps) {
        self.title = title
        self.progress = progress
        self.counters = counters
        self.onCancel = onCancel
        self.steps = steps()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: Space.m) {
                ScanPulse(size: 40)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(Typo.headline)
                    Text(PathFormat.middleTruncated(progress?.currentPath ?? (counters ? "Preparing…" : "This takes a few seconds"), max: 74))
                        .font(Typo.mono)
                        .foregroundStyle(Palette.textTertiary)
                        .lineLimit(1)
                        .contentTransition(.opacity)
                        .animation(.easeOut(duration: 0.2), value: progress?.currentPath)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if counters {
                    counter(CountFormat.grouped(progress?.itemsFound ?? 0), "items found")
                    counter(ByteFormat.string(progress?.bytesFound ?? 0), "about, so far").frame(minWidth: 110, alignment: .trailing)
                }
                if let onCancel {
                    Button("Cancel", action: onCancel).buttonStyle(CAButtonStyle(.secondary))
                }
            }
            ProgressBar(fraction: progress?.fraction)
            steps
        }
        .padding(22)
        .tideSurface(radius: Radius.hero)
        .revealOnAppear()
    }

    private func counter(_ value: String, _ label: String) -> some View {
        VStack(alignment: .trailing, spacing: 3) {
            Text(value).font(Typo.number(22)).contentTransition(.numericText()).animation(Motion.counter, value: value)
            Text(label).font(Typo.caption).foregroundStyle(Palette.textTertiary)
        }
    }
}

public extension ScanProgressPanel where Steps == EmptyView {
    init(title: String, progress: ScanProgress?, counters: Bool = true, onCancel: (() -> Void)? = nil) {
        self.init(title: title, progress: progress, counters: counters, onCancel: onCancel) { EmptyView() }
    }
}

/// 6 pt accent bar; indeterminate when `fraction` is nil.
public struct ProgressBar: View {
    let fraction: Double?
    @State private var phase: CGFloat = -0.3

    public init(fraction: Double?) {
        self.fraction = fraction
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.fillTrack)
                if let fraction {
                    Capsule().fill(Palette.accent)
                        .frame(width: max(6, geo.size.width * CGFloat(min(max(fraction, 0), 1))))
                        .shimmer(fraction < 1)
                        .animation(.smooth(duration: 0.5), value: fraction)
                } else {
                    Capsule().fill(Palette.accent)
                        .frame(width: geo.size.width * 0.3)
                        .offset(x: geo.size.width * phase)
                        .onAppear {
                            withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) { phase = 1 }
                        }
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: 6)
    }
}

/// One line of the scan checklist ("✓ User caches 3.1 GB").
public struct ScanStepRow: View {
    public enum State { case done, running, pending }
    let title: String
    let state: State
    let note: String

    public init(_ title: String, state: State, note: String = "") {
        self.title = title
        self.state = state
        self.note = note
    }

    public var body: some View {
        HStack(spacing: 9) {
            Group {
                switch state {
                case .done: Image(systemName: "checkmark").foregroundStyle(Palette.riskSafe)
                case .running: ProgressView().controlSize(.mini)
                case .pending: Image(systemName: "circle").foregroundStyle(Palette.textTertiary)
                }
            }
            .font(.system(size: 11, weight: .bold))
            .frame(width: 14)
            Text(title).foregroundStyle(state == .pending ? Palette.textTertiary : Palette.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(state == .running ? "scanning" : note).font(Typo.caption.monospacedDigit()).foregroundStyle(Palette.textTertiary)
        }
        .font(Typo.body)
    }
}

// MARK: - Confirmation dialog

public struct ConfirmRow: Identifiable {
    public let id: String
    public let symbol: String
    public let title: String
    public let count: Int
    public let bytes: Int64

    public init(id: String, symbol: String, title: String, count: Int, bytes: Int64) {
        self.id = id
        self.symbol = symbol
        self.title = title
        self.count = count
        self.bytes = bytes
    }
}

/// "Move N items to Trash?" with per-category summary, admin warning and "Don't ask again".
public struct ConfirmRemovalDialog: View {
    let count: Int
    let bytes: Int64
    let rows: [ConfirmRow]
    let dryRun: Bool
    let deletesPermanently: Bool
    let needsAdmin: Bool
    @Binding var dontAskAgain: Bool
    let onCancel: () -> Void
    let onConfirm: () -> Void

    public init(count: Int, bytes: Int64, rows: [ConfirmRow], dryRun: Bool, deletesPermanently: Bool = false, needsAdmin: Bool = false,
                dontAskAgain: Binding<Bool>, onCancel: @escaping () -> Void, onConfirm: @escaping () -> Void) {
        self.count = count
        self.bytes = bytes
        self.rows = rows
        self.dryRun = dryRun
        self.deletesPermanently = deletesPermanently
        self.needsAdmin = needsAdmin
        self._dontAskAgain = dontAskAgain
        self.onCancel = onCancel
        self.onConfirm = onConfirm
    }

    private var title: String {
        dryRun ? "Simulate moving \(CountFormat.items(count)) to Trash?" : "Move \(CountFormat.items(count)) to Trash?"
    }

    private var message: String {
        let base = "About \(ByteFormat.string(bytes)) from \(rows.count) \(rows.count == 1 ? "category" : "categories")."
        if dryRun { return base + " Dry run is on, so nothing will change; you get the same report." }
        if deletesPermanently { return base + " Caches marked as rebuildable are deleted permanently, everything else goes to Trash." }
        return base + " Nothing is deleted permanently; restore from Trash any time before you empty it."
    }

    public var body: some View {
        DialogCard {
            HStack(alignment: .top, spacing: 14) {
                IconTile(Symbol.trash, size: 40)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 16, weight: .medium))
                    Text(message).font(Typo.body).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(spacing: 0) {
                ForEach(rows.prefix(6)) { row in
                    HStack(spacing: 8) {
                        Image(systemName: row.symbol).foregroundStyle(Palette.textSecondary).frame(width: 16)
                        Text(row.title).frame(maxWidth: .infinity, alignment: .leading)
                        Text(CountFormat.items(row.count)).foregroundStyle(Palette.textTertiary)
                        Text(ByteFormat.string(row.bytes)).frame(width: 64, alignment: .trailing)
                    }
                    .font(.system(size: 12.5).monospacedDigit())
                    .frame(height: 30)
                    .bottomHairline()
                }
                if rows.count > 6 {
                    Text("and \(rows.count - 6) more").font(Typo.caption).foregroundStyle(Palette.textTertiary).frame(height: 26)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(Palette.fillTrack, in: RoundedRectangle(cornerRadius: Radius.callout))

            if needsAdmin {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "lock").foregroundStyle(Palette.riskReview)
                    (Text("macOS will ask for your administrator password. ").fontWeight(.medium)
                        + Text("Some items live in /Library, which only an administrator can change.").foregroundColor(Palette.textSecondary))
                        .font(.system(size: 12.5))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Palette.riskReviewSoft, in: RoundedRectangle(cornerRadius: Radius.callout))
            }

            HStack(spacing: 9) {
                CACheckbox(isOn: dontAskAgain) { dontAskAgain.toggle() }
                Text("Don't ask again for Safe items").font(.system(size: 12.5)).foregroundStyle(Palette.textSecondary)
            }
            .contentShape(Rectangle())
            .onTapGesture { dontAskAgain.toggle() }

            HStack(spacing: 8) {
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(CAButtonStyle(.secondary, size: .large))
                    .keyboardShortcut(.cancelAction)
                Button(action: onConfirm) {
                    Text(needsAdmin ? "Continue" : dryRun ? "Run dry run" : "Move to Trash")
                }
                .buttonStyle(CAButtonStyle(.primaryFilled, size: .large))
                .keyboardShortcut(.defaultAction)
            }
        }
    }
}

// MARK: - Result summary

/// After a cleanup: freed space (estimated vs measured), counts, details, Undo / History.
public struct ResultSummaryView: View {
    let report: RemoveReport
    let onUndo: (() -> Void)?
    let onHistory: () -> Void
    @State private var showDetails = false

    public init(report: RemoveReport, onUndo: (() -> Void)?, onHistory: @escaping () -> Void) {
        self.report = report
        self.onUndo = onUndo
        self.onHistory = onHistory
    }

    private var freedCaption: String {
        if report.dryRun { return "would be freed (dry run)" }
        if report.mode == .trash { return "moved to the Trash, freed when you empty it" }
        if let m = report.freedBytesMeasured, m > 0 { return "freed, measured on the volume" }
        return "freed (estimated)"
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                CountUpBytes(report.freedBytes).font(Typo.number(30))
                Text(freedCaption)
                    .font(Typo.body).foregroundStyle(Palette.textSecondary)
            }
            HStack(spacing: Space.l) {
                stat("\(report.succeeded.count)", "succeeded", Palette.riskSafe)
                stat("\(report.skippedNeedsAdmin.count)", "skipped", Palette.riskReview)
                stat("\(report.failed.count)", "failed", Palette.riskCaution)
            }
            if !report.failed.isEmpty {
                DisclosureGroup("Details", isExpanded: $showDetails) {
                    ForEach(report.failed, id: \.self) { failure in
                        Text("\(failure.path): \(failure.message)").font(Typo.monoSmall).foregroundStyle(Palette.textSecondary)
                    }
                }
                .font(Typo.caption)
            }
            HStack(spacing: 8) {
                if let onUndo { Button("Undo", action: onUndo).buttonStyle(CAButtonStyle(.primary)) }
                Button("View in History", action: onHistory).buttonStyle(CAButtonStyle(.secondary))
            }
        }
        .card(radius: Radius.hero, padding: 22)
    }

    private func stat(_ value: String, _ label: String, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(value).font(Typo.bodyMedium.monospacedDigit())
            Text(label).font(Typo.caption).foregroundStyle(Palette.textTertiary)
        }
    }
}
