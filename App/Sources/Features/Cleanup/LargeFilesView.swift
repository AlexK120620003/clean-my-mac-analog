import CleanCoreKit
import CleanUI
import SwiftUI

/// Brief 5.5. Sample data until WP2 (LargeFilesScanner + QuickLook).
struct LargeFilesView: View {
    @Environment(AppModel.self) private var app
    @State private var minSize: Int64 = 50_000_000
    @State private var age = 0
    @State private var kind: SampleData.LargeFile.Kind?
    @State private var groupByKind = true
    @State private var selection: Set<UUID> = []

    private var files: [SampleData.LargeFile] {
        SampleData.largeFiles.filter { f in
            f.size >= minSize
                && (age == 0 || f.lastOpened < Date().addingTimeInterval(-Double(age) * 30 * 86_400))
                && (kind == nil || f.kind == kind)
        }
        .sorted { $0.size > $1.size }
    }

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader("Large & Old Files", subtitle: "Big files you have not opened in a while. Press Space to preview.") {
                SampleDataTag()
                Button { notWiredYet(app, "WP2") } label: { Label("Rescan", systemImage: Symbol.rescan) }
                    .buttonStyle(CAButtonStyle(.secondary))
            }
            HStack(spacing: 8) {
                FilterMenu("Size", options: [(50_000_000, "50 MB+"), (100_000_000, "100 MB+"), (500_000_000, "500 MB+"), (1_000_000_000, "1 GB+")], selection: $minSize)
                FilterMenu("Last opened", options: [(0, "Any time"), (3, "3+ months"), (6, "6+ months"), (12, "1 year+")], selection: $age)
                FilterMenu("Kind", options: [(nil, "All kinds")] + SampleData.LargeFile.Kind.allCases.map { (Optional($0), $0.rawValue) }, selection: $kind)
                Spacer()
                SegmentedPill([(true, "By kind", nil), (false, "By folder", nil)], selection: $groupByKind)
            }
            .padding(.horizontal, Space.gutter)
            .padding(.bottom, Space.s)

            TableHeader(columns: [Column("Name and folder"), Column("Last opened", 110), Column("Size", 80, .trailing)], leadingInset: 15)
                .topHairline()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    ForEach(groups, id: \.0) { title, items in
                        Section {
                            ForEach(items) { file in row(file) }
                        } header: {
                            Text("\(title) · \(ByteFormat.string(items.reduce(0) { $0 + $1.size }))")
                                .font(Typo.caption2).foregroundStyle(Palette.textTertiary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, Space.l).frame(height: 26)
                                .background(Palette.backgroundPrimary)
                        }
                    }
                }
            }
            SelectionFooter(
                summary: Text("Selected ") + Text(CountFormat.items(selection.count)).fontWeight(.medium)
                    + Text(", about ") + Text(ByteFormat.string(SampleData.largeFiles.filter { selection.contains($0.id) }.reduce(0) { $0 + $1.size })).fontWeight(.medium),
                note: "Files go to Trash. Nothing is selected for you: these are your files."
            ) {
                Button { notWiredYet(app, "WP2") } label: { Label("Move to Trash", systemImage: Symbol.trash) }
                    .buttonStyle(CAButtonStyle(.primary, size: .large))
                    .disabled(selection.isEmpty)
            }
        }
    }

    private var groups: [(String, [SampleData.LargeFile])] {
        let key: (SampleData.LargeFile) -> String = groupByKind ? { $0.kind.rawValue } : { $0.folder }
        let dict = Dictionary(grouping: files, by: key)
        return dict.map { ($0.key, $0.value) }.sorted { $0.1.reduce(0) { $0 + $1.size } > $1.1.reduce(0) { $0 + $1.size } }
    }

    private func row(_ file: SampleData.LargeFile) -> some View {
        HoverRow(minHeight: 48, selected: selection.contains(file.id)) {
            CACheckbox(isOn: selection.contains(file.id)) { toggle(file) }
            Image(systemName: file.symbol).font(.system(size: 18)).foregroundStyle(Palette.viz1).frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(file.name).lineLimit(1)
                Text(file.folder).font(Typo.monoSmall).foregroundStyle(Palette.textTertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(RelativeDay.string(file.lastOpened)).font(Typo.caption).foregroundStyle(Palette.textSecondary).frame(width: 110, alignment: .leading)
            Text(ByteFormat.string(file.size)).monospacedDigit().frame(width: 80, alignment: .trailing)
        }
        .font(Typo.body)
        .onTapGesture { toggle(file) }
    }

    private func toggle(_ f: SampleData.LargeFile) {
        if selection.contains(f.id) { selection.remove(f.id) } else { selection.insert(f.id) }
    }
}
