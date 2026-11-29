import AppKit
import CleanCoreKit
import CleanMacKit
import CleanUI
import ImageIO
import SwiftUI

/// Similar Photos tab: groups of photos that look alike, side by side, with a suggested best
/// one. Nothing is pre-selected; "Select all but best" does it per group or for all groups.
struct SimilarPhotosSection: View {
    @Environment(AppModel.self) private var app
    let preview: (URL, [URL]) -> Void

    private var model: DuplicatesModel { app.duplicates }

    var body: some View {
        if !model.similarAvailable {
            EmptyStateView(symbol: "photo.on.rectangle", title: "Not available in demo mode",
                           message: "Similar Photos analyses real images with Vision. Turn off demo data in Settings > Advanced to use it.")
        } else {
            switch model.photoPhase {
            case .idle:
                EmptyStateView(symbol: "photo.on.rectangle", title: "Not scanned yet",
                               message: "Find photos that look alike: bursts, edits and resized exports. Analysis runs on this Mac only.",
                               actionTitle: "Scan Photos", action: { model.startPhotoScan(settings: app.settings) })
            case let .scanning(progress):
                DuplicateProgressPanel(
                    title: "Looking for similar photos",
                    path: progress?.currentPath,
                    primary: (CountFormat.grouped(progress?.photosAnalyzed ?? 0), "photos analysed"),
                    detail: progress.map { $0.fraction == nil ? "Finding photos, \($0.photosFound) so far" : "Analysing \($0.photosAnalyzed) of \($0.photosFound)" }
                        ?? "Finding photos",
                    fraction: progress?.fraction,
                    onCancel: model.cancelPhotoScan
                )
                .padding(.horizontal, Space.gutter)
                .frame(maxHeight: .infinity, alignment: .top)
            case let .failed(message):
                ErrorStateView(message: message) { model.startPhotoScan(settings: app.settings) }
            case .results:
                results
            }
        }
    }

    private var results: some View {
        @Bindable var model = model
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                InfoCallout("Grouped by how they look, not by bytes. The suggested photo is the sharpest, largest one; you choose what goes.")
                FilterMenu("Match", options: SimilarityLevel.allCases.map { ($0, $0.title) }, selection: $model.level)
            }
            .padding(.horizontal, Space.gutter)
            .padding(.bottom, Space.s)

            if model.photoGroups.isEmpty {
                EmptyStateView(title: "No similar photos found",
                               message: "Try a looser match, or scan another folder.")
                    .topHairline()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Space.m) {
                        ForEach(model.photoGroups) { group in
                            groupCard(group)
                        }
                    }
                    .padding(.horizontal, Space.gutter)
                    .padding(.vertical, Space.m)
                }
                .topHairline()
            }
            footer
        }
    }

    private func groupCard(_ group: SimilarPhotoGroup) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                PageSectionTitle(title: "\(group.best.name), \(group.photos.count) photos",
                                 detail: "\(ByteFormat.string(group.extraBytes)) besides the best")
                Spacer()
                Button("Select all but best") { model.selectAllButBest(group) }
                    .buttonStyle(CAButtonStyle(.secondary, size: .small))
            }
            // Wraps instead of scrolling sideways, so every photo is visible; best first,
            // then the others from most to least alike.
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 168, maximum: 168), spacing: 10, alignment: .top)],
                      alignment: .leading, spacing: 12) {
                ForEach(Self.displayOrder(group), id: \.self) { index in
                    tile(group.photos[index], group: group, isBest: index == group.bestIndex)
                }
            }
        }
        .card()
    }

    static func displayOrder(_ group: SimilarPhotoGroup) -> [Int] {
        let others = group.photos.indices.filter { $0 != group.bestIndex }
            .sorted { group.photos[$0].distance != group.photos[$1].distance ? group.photos[$0].distance < group.photos[$1].distance : $0 < $1 }
        return [group.bestIndex] + others
    }

    private func tile(_ photo: SimilarPhoto, group: SimilarPhotoGroup, isBest: Bool) -> some View {
        let selected = model.photoSelection.contains(photo.path)
        let blocked = model.photoBlocked.contains(photo.path)
        return VStack(alignment: .leading, spacing: 6) {
            PhotoThumbnail(path: photo.path)
                .frame(width: 168, height: 126)
                .clipShape(RoundedRectangle(cornerRadius: Radius.button))
                .overlay(RoundedRectangle(cornerRadius: Radius.button)
                    .strokeBorder(selected ? Palette.riskCaution : isBest ? Palette.riskSafe : .clear, lineWidth: 2))
                .overlay(alignment: .topLeading) {
                    if blocked {
                        badge(Tag(text: "Protected", symbol: "lock"))
                            .help("This location is protected from removal (outside your home folder, home folder root or an exclusion).")
                    } else {
                        CACheckbox(isOn: selected) { toggle(photo, group) }
                            .padding(4)
                            .background(Palette.surfaceCard.opacity(0.85), in: RoundedRectangle(cornerRadius: 6))
                            .padding(6)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if isBest { badge(Tag(text: "Best", tint: Palette.riskSafe, background: Palette.riskSafeSoft)) }
                }
                .onTapGesture(count: 2) { preview(photo.url, group.photos.map(\.url)) }
                .onTapGesture { toggle(photo, group) }
            Text(photo.name).font(Typo.caption).lineLimit(1).truncationMode(.middle)
            Text("\(photo.pixelWidth) × \(photo.pixelHeight) · \(ByteFormat.string(photo.allocatedSize))")
                .font(Typo.caption2).foregroundStyle(Palette.textTertiary)
            Text(PathFormat.abbreviated((photo.path as NSString).deletingLastPathComponent, home: model.home))
                .font(Typo.monoSmall).foregroundStyle(Palette.textTertiary).lineLimit(1).truncationMode(.middle)
        }
        .frame(width: 168)
        .contextMenu {
            Button("Quick Look") { preview(photo.url, group.photos.map(\.url)) }
            Button("Reveal in Finder") { Finder.reveal([photo.url]) }
        }
        .help(photo.path)
    }

    /// Tags sit on top of photos, so they get an opaque card behind them.
    private func badge(_ tag: Tag) -> some View {
        tag.background(Palette.surfaceCard, in: RoundedRectangle(cornerRadius: Radius.row)).padding(6)
    }

    private func toggle(_ photo: SimilarPhoto, _ group: SimilarPhotoGroup) {
        if !model.togglePhoto(photo, in: group), !model.photoBlocked.contains(photo.path) {
            app.showToast("At least one photo of each group is kept. Deselect another photo first.")
        }
    }

    private var footer: some View {
        SelectionFooter(
            summary: Text("Selected ") + Text(CountFormat.items(model.selectedPhotos.count)).fontWeight(.medium)
                + Text(", about ") + Text(ByteFormat.string(model.selectedPhotoBytes)).fontWeight(.medium),
            note: app.settings.dryRun ? "Dry run is on: nothing will be changed. Turn it off in Settings."
                : "Nothing is selected for you. Photos go to Trash.",
            noteSymbol: app.settings.dryRun ? "eye" : Symbol.trash
        ) {
            Button("Select all but best") { model.selectAllButBestEverywhere() }
                .buttonStyle(CAButtonStyle(.secondary, size: .large))
                .disabled(model.photoGroups.isEmpty)
            Button { model.confirming = .similar } label: { Label("Move to Trash", systemImage: Symbol.trash) }
                .buttonStyle(CAButtonStyle(.primary, size: .large))
                .disabled(model.photoSelection.isEmpty || model.isRemoving || model.photoPhase != .results)
        }
    }
}

/// Thumbnail decoded off the main thread with ImageIO (EXIF orientation applied).
struct PhotoThumbnail: View {
    let path: String
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Palette.fillTrack
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "photo").font(.system(size: 22)).foregroundStyle(Palette.textTertiary)
            }
        }
        .task(id: path) {
            image = await Self.load(path)
        }
    }

    /// CGImage is immutable; the box only carries it across the actor hop.
    private struct ImageBox: @unchecked Sendable { let image: CGImage }

    static func load(_ path: String) async -> NSImage? {
        let box = await Task.detached(priority: .utility) { () -> ImageBox? in
            let url = URL(fileURLWithPath: path) as CFURL
            guard let source = CGImageSourceCreateWithURL(url, nil) else { return nil }
            let options = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 360,
            ] as CFDictionary
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options).map(ImageBox.init)
        }.value
        guard let cg = box?.image else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}
