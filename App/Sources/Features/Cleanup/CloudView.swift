import CleanCoreKit
import CleanMacKit
import CleanUI
import SwiftUI

/// Brief 5.16. Cloud folders on this Mac: downloaded versus cloud-only, and the largest
/// downloaded files with "Remove download" (the file stays in the cloud).
struct CloudView: View {
    @Environment(AppModel.self) private var app

    private var model: CloudModel { app.cloud }
    /// Without Full Disk Access macOS asks about every cloud folder; scan only when asked to.
    private var canScanQuietly: Bool { app.env.isDemo || app.fullDiskAccess == .granted }

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            ModuleHeader("Cloud", subtitle: "Cloud folders on this Mac: how much is downloaded locally versus kept in the cloud.", meta: meta) {
                if model.phase == .scanning {
                    ProgressView().controlSize(.small)
                } else if model.scan != nil {
                    Button { model.startScan() } label: { Label("Rescan", systemImage: Symbol.rescan) }
                        .buttonStyle(CAButtonStyle(.secondary))
                }
            }
            content
        }
        .task(id: app.env.isDemo) {
            if model.scan == nil, canScanQuietly { model.startScan() }
        }
        .confirmationDialog(model.pendingRemove.map { "Remove the download of \($0.name)?" } ?? "",
                            isPresented: Binding(get: { model.pendingRemove != nil }, set: { if !$0 { model.pendingRemove = nil } }),
                            presenting: model.pendingRemove) { file in
            Button(app.settings.dryRun ? "Remove download (dry run)" : "Remove download") { Task { await model.removeDownload(file, app: app) } }
            Button("Cancel", role: .cancel) { model.pendingRemove = nil }
        } message: { file in
            Text(app.settings.dryRun
                ? "Dry run is on: nothing will change. Without it, \(ByteFormat.string(file.sizeBytes)) would be freed and the file would stay in \(file.providerName)."
                : "Frees \(ByteFormat.string(file.sizeBytes)) on this Mac. The file stays in \(file.providerName) and downloads again when you open it.")
        }
    }

    private var meta: String? {
        guard let scan = model.scan else { return nil }
        return "Scanned \(scan.date.formatted(.relative(presentation: .named))) · \(ByteFormat.string(scan.localBytes)) on this Mac"
            + (app.env.isDemo ? " · demo data" : "")
    }

    @ViewBuilder
    private var content: some View {
        if let scan = model.scan {
            if scan.folders.isEmpty {
                EmptyStateView(symbol: Symbol.cloud, title: "No cloud folders on this Mac",
                               message: "iCloud Drive is off and no cloud app (Google Drive, OneDrive, Dropbox, Box) keeps a folder here.")
            } else {
                results(scan)
            }
        } else if model.phase == .scanning {
            ScanProgressPanel(title: "Measuring cloud folders", progress: nil, counters: false)
                .padding(.horizontal, Space.gutter)
                .frame(maxHeight: .infinity, alignment: .top)
        } else {
            VStack(spacing: 0) {
                PermissionCallout(message: "Cloud folders are protected by macOS. With Full Disk Access they are measured without questions.",
                                  action: app.openFullDiskAccess)
                    .padding(.horizontal, Space.gutter)
                    .padding(.bottom, 14)
                EmptyStateView(symbol: Symbol.cloud, title: "Cloud folders are not measured yet",
                               message: "Without Full Disk Access macOS asks about each cloud folder separately. Nothing is downloaded or changed by measuring.",
                               actionTitle: "Measure anyway", action: { model.startScan() })
                    .topHairline()
            }
            .onChange(of: app.fullDiskAccess) { if canScanQuietly { model.startScan() } }
        }
    }

    private func results(_ scan: CloudScan) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.l) {
                if scan.needsAccess, app.fullDiskAccess != .granted {
                    PermissionCallout(message: "macOS did not let CleanAnalog list some cloud folders. Allow Full Disk Access, then rescan.",
                                      action: app.openFullDiskAccess)
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(scan.folders) { folderCard($0, optimizeStorage: scan.optimizeStorage) }
                }
                PageSectionTitle(title: "Large files downloaded locally", detail: "Removing the download keeps the file in the cloud.")
                if scan.largeLocal.isEmpty {
                    InfoCallout("No downloaded file in a cloud folder is larger than 20 MB.", symbol: Symbol.checkCircle)
                } else {
                    VStack(spacing: 0) {
                        ForEach(scan.largeLocal) { largeRow($0) }
                    }
                    .tideSurface(radius: Radius.card)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.card))
                    if app.settings.dryRun {
                        InfoCallout("Dry run is on: Remove download only shows what would happen. Turn it off in Settings.", symbol: "eye")
                    }
                }
            }
            .padding(.horizontal, Space.gutter)
            .padding(.bottom, Space.gutter)
        }
    }

    // MARK: Folder card

    private func folderCard(_ folder: CloudFolderUsage, optimizeStorage: Bool?) -> some View {
        let provider = folder.provider
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                IconTile(symbol(provider.kind))
                VStack(alignment: .leading, spacing: 1) {
                    Text(provider.name).font(Typo.bodyMedium)
                    if let account = provider.account {
                        Text(account).font(Typo.caption2).foregroundStyle(Palette.textTertiary).lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer()
                if let status = status(folder, optimizeStorage: optimizeStorage) {
                    Text(status).font(Typo.caption).foregroundStyle(Palette.textTertiary)
                }
            }
            if folder.unreadable {
                Text("Not readable").font(Typo.number(22))
                Text("macOS did not let CleanAnalog list this folder.").font(Typo.caption).foregroundStyle(Palette.textTertiary)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(ByteFormat.string(folder.localBytes)).font(Typo.number(22))
                    Text("on this Mac of \(ByteFormat.string(folder.totalBytes)) in the folder").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                }
                MeterBar(folder.totalBytes > 0 ? Double(folder.localBytes) / Double(folder.totalBytes) : 0, height: 6)
                Text(counts(folder)).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 118, alignment: .topLeading)
        .card()
        .contextMenu {
            if !app.env.isDemo { Button("Show in Finder") { Finder.reveal([provider.roots[0]]) } }
        }
    }

    private func symbol(_ kind: CloudProviderKind) -> String {
        switch kind {
        case .iCloudDrive: "icloud"
        case .googleDrive: "externaldrive.connected.to.line.below"
        case .oneDrive: "cloud"
        case .dropbox, .box: "shippingbox"
        case .other: "externaldrive.badge.icloud"
        }
    }

    private func status(_ folder: CloudFolderUsage, optimizeStorage: Bool?) -> String? {
        guard folder.provider.kind == .iCloudDrive, let optimizeStorage else { return nil }
        return optimizeStorage ? "Optimize Mac Storage on" : "Optimize Mac Storage off"
    }

    private func counts(_ folder: CloudFolderUsage) -> String {
        var parts = ["\(CountFormat.grouped(folder.localFiles)) downloaded", "\(CountFormat.grouped(folder.cloudOnlyFiles)) cloud-only files"]
        if folder.unlistedFolders > 0 {
            parts.append("\(CountFormat.grouped(folder.unlistedFolders)) folder\(folder.unlistedFolders == 1 ? "" : "s") not opened yet (size unknown)")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Large files

    private func largeRow(_ file: CloudLocalFile) -> some View {
        let busy = model.removing.contains(file.id)
        return HoverRow(minHeight: 48) {
            Image(systemName: "icloud.and.arrow.down").foregroundStyle(Palette.viz1).frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(file.name).lineLimit(1).truncationMode(.middle)
                Text(PathFormat.abbreviated(file.url.deletingLastPathComponent().path, home: app.env.fileSystem.homeDirectory.path))
                    .font(Typo.monoSmall).foregroundStyle(Palette.textTertiary).lineLimit(1).truncationMode(.head)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(file.providerName).font(Typo.caption).foregroundStyle(Palette.textTertiary).frame(width: 120, alignment: .leading)
            Text(ByteFormat.string(file.sizeBytes)).monospacedDigit().frame(width: 70, alignment: .trailing)
            Group {
                if busy {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Remove download") { model.pendingRemove = file }
                        .buttonStyle(CAButtonStyle(.secondary, size: .small))
                        .help("Keeps the file in \(file.providerName) and frees its space on this Mac.")
                }
            }
            .frame(width: 130, alignment: .trailing)
        }
        .font(Typo.body)
        .contextMenu {
            if !app.env.isDemo { Button("Reveal in Finder") { Finder.reveal([file.url]) } }
            Button("Copy path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(file.url.path, forType: .string)
            }
        }
    }
}
