import CleanCoreKit
import CleanMacKit
import CleanUI
import Foundation
import Observation

/// Downloads (brief 5.7): files in ~/Downloads with where they came from, installers matched to
/// installed apps, and the attachments Mail keeps on disk. Read with `DownloadsScanner`, removed
/// to the Trash only through `SafeRemover` (dry run aware). Nothing is pre-selected.
@MainActor
@Observable
final class DownloadsModel {
    enum Phase: Equatable {
        case idle, scanning, results
    }

    enum Tab: Hashable { case downloads, installers, mail }

    private(set) var env: AppEnvironment
    private(set) var phase: Phase = .idle
    private(set) var downloads: [DownloadEntry] = []
    private(set) var mailAttachments: [DownloadEntry] = []
    private(set) var downloadsUnreadable = false
    private(set) var mailUnreadable = false
    private(set) var finishedAt: Date?
    /// Items the removal policy would refuse (exclusions in Settings).
    private(set) var blocked: Set<DownloadEntry.ID> = []
    var tab: Tab = .downloads {
        didSet { if tab != oldValue { selection = [] } }
    }
    var selection: Set<DownloadEntry.ID> = []
    var isConfirming = false
    var isRemoving = false

    private var scanTask: Task<Void, Never>?

    init(env: AppEnvironment) {
        self.env = env
    }

    func reset(env: AppEnvironment) {
        scanTask?.cancel()
        self.env = env
        phase = .idle
        downloads = []
        mailAttachments = []
        blocked = []
        selection = []
        finishedAt = nil
        isConfirming = false
    }

    // MARK: Derived

    var rows: [DownloadEntry] { rows(for: tab) }

    func rows(for tab: Tab) -> [DownloadEntry] {
        switch tab {
        case .downloads: downloads
        case .installers: downloads.filter { $0.kind == .installer }
        case .mail: mailAttachments
        }
    }

    func bytes(for tab: Tab) -> Int64 { rows(for: tab).reduce(0) { $0 + $1.item.sizeBytes } }

    var selectedEntries: [DownloadEntry] { rows.filter { selection.contains($0.id) && !blocked.contains($0.id) } }
    var selectedBytes: Int64 { selectedEntries.reduce(0) { $0 + $1.item.sizeBytes } }

    func isSelectable(_ entry: DownloadEntry) -> Bool { !blocked.contains(entry.id) }

    var checkState: CheckState {
        let selectable = rows.filter(isSelectable)
        let n = selectable.filter { selection.contains($0.id) }.count
        return n == 0 ? .off : n == selectable.count ? .on : .mixed
    }

    func toggleAll() {
        let selectable = rows.filter(isSelectable)
        if checkState == .on { selectable.forEach { selection.remove($0.id) } } else { selectable.forEach { selection.insert($0.id) } }
    }

    func toggle(_ entry: DownloadEntry) {
        guard isSelectable(entry) else { return }
        if selection.contains(entry.id) { selection.remove(entry.id) } else { selection.insert(entry.id) }
    }

    /// Installers whose app is already in Applications: the ones worth removing first.
    func selectInstalledInstallers() {
        selection = Set(rows(for: .installers).filter { $0.installedApp != nil && isSelectable($0) }.map(\.id))
    }

    // MARK: Scan

    func startScan(settings: AppSettings) {
        scanTask?.cancel()
        phase = .scanning
        let env = env
        let exclusions = settings.exclusions
        scanTask = Task { [weak self] in
            let apps = await env.appScanner().installedApps()
            let scanner = DownloadsScanner(fileSystem: env.fileSystem, sources: env.downloadSources, installedApps: apps)
            let result = await Task.detached(priority: .userInitiated) { scanner.scan() }.value
            guard !Task.isCancelled, let self else { return }
            self.apply(result, exclusions: exclusions)
        }
    }

    private func apply(_ result: DownloadsScanResult, exclusions: [String]) {
        downloads = result.downloads
        mailAttachments = result.mailAttachments
        downloadsUnreadable = result.downloadsUnreadable
        mailUnreadable = result.mailUnreadable
        finishedAt = result.finishedAt
        let userFiles = env.userFilesPolicy(exclusions: exclusions)
        let mail = mailPolicy(exclusions: exclusions)
        blocked = Set(downloads.filter { !userFiles.check($0.item.url, mode: .trash).isAllowed }.map(\.id)
            + mailAttachments.filter { !mail.check($0.item.url, mode: .trash).isAllowed || !MailAttachmentFinder.isAttachmentPath($0.item.url) }.map(\.id))
        let ids = Set((downloads + mailAttachments).map(\.id))
        selection = selection.filter { ids.contains($0) && !blocked.contains($0) }
        phase = .results
    }

    private func mailPolicy(exclusions: [String]) -> SafetyPolicy {
        MailAttachmentFinder.policy(home: env.fileSystem.homeDirectory.path, exclusions: exclusions)
    }

    // MARK: Remove

    func removeSelected(app: AppModel) async {
        let chosen = selectedEntries
        guard !chosen.isEmpty else { return }
        let settings = app.settings
        let mailItems = chosen.filter { $0.kind == .mailAttachment }.map(\.item)
        let fileItems = chosen.filter { $0.kind != .mailAttachment }.map(\.item)
        // Mail rewrites its store while it runs; pulling attachments from under it can confuse it.
        if !mailItems.isEmpty, !settings.dryRun, !env.isDemo, RunningApps.bundleIdentifiers().contains("com.apple.mail") {
            app.showToast("Quit Mail first, then remove the attachments.")
            return
        }
        isRemoving = true
        defer { isRemoving = false }
        var reports: [RemoveReport] = []
        if !fileItems.isEmpty {
            reports.append(await env.userFilesRemover(exclusions: settings.exclusions)
                .remove(RemoveRequest(items: fileItems, modeOverride: .trash, dryRun: settings.dryRun, unchangedSince: finishedAt)))
        }
        if !mailItems.isEmpty {
            reports.append(await mailRemover(exclusions: settings.exclusions)
                .remove(RemoveRequest(items: mailItems, modeOverride: .trash, dryRun: settings.dryRun, unchangedSince: finishedAt)))
        }
        let report = JunkRemovalPlan.merge(reports, dryRun: settings.dryRun)

        let count = CountFormat.items(report.succeeded.count)
        let size = ByteFormat.about(report.freedBytesEstimated)
        if report.dryRun {
            app.showToast("Dry run: \(count) would go to Trash, \(size). Nothing changed.",
                          secondaryTitle: "Turn off dry run", secondary: { app.selection = .settings })
            return
        }
        let removed = Set(report.succeeded)
        selection.subtract(removed)
        downloads.removeAll { removed.contains($0.id) }
        mailAttachments.removeAll { removed.contains($0.id) }
        let trashed = report.trashed
        app.showToast(
            "Moved \(count) to Trash, \(size)\(report.problemsNote)",
            undo: report.canUndo ? { [weak self] in self?.undo(trashed, app: app) } : nil,
            secondaryTitle: report.canUndo ? "Reveal in Trash" : nil,
            secondary: report.canUndo ? { Finder.revealTrash() } : nil
        )
    }

    private func mailRemover(exclusions: [String]) -> SafeRemover {
        SafeRemover(fileSystem: env.fileSystem, operations: env.operations, policy: mailPolicy(exclusions: exclusions), log: env.log)
    }

    private func undo(_ trashed: [TrashedItem], app: AppModel) {
        // Each remover only restores into the places it was allowed to clean.
        let exclusions = app.settings.exclusions
        let mail = trashed.filter { MailAttachmentFinder.isAttachmentPath($0.originalURL) }
        let files = trashed.filter { !MailAttachmentFinder.isAttachmentPath($0.originalURL) }
        let failed = env.userFilesRemover(exclusions: exclusions).restore(files) + mailRemover(exclusions: exclusions).restore(mail)
        app.showToast(failed.isEmpty ? "Restored \(CountFormat.items(trashed.count)) from Trash"
                                     : "Restored \(trashed.count - failed.count), \(failed.count) could not be put back")
        startScan(settings: app.settings)
    }
}
