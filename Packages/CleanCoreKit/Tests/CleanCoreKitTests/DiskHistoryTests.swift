import Foundation
import Testing
@testable import CleanCoreKit

@Suite("Disk History")
struct DiskHistoryTests {
    let home = "/Users/t"
    let gb: Int64 = 1_000_000_000

    private func sample(_ day: Double, free: Int64, folders: [String: Int64]? = nil, roots: [String]? = nil) -> DiskSample {
        DiskSample(date: Date(timeIntervalSince1970: 1_800_000_000 + day * 86_400), free: free, purgeable: 0, total: 500 * gb,
                   folders: folders, roots: roots ?? (folders == nil ? nil : [home]))
    }

    @Test func comparisonGoesDownToWhatGrew() throws {
        let docker = home + "/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw"
        let a = sample(0, free: 100 * gb, folders: [
            home: 60 * gb, home + "/Library": 30 * gb, home + "/Library/Containers": 20 * gb,
            home + "/Library/Containers/com.docker.docker": 12 * gb, home + "/Library/Containers/com.docker.docker/Data": 12 * gb,
            home + "/Library/Containers/com.docker.docker/Data/vms": 12 * gb, home + "/Library/Containers/com.docker.docker/Data/vms/0": 12 * gb,
            home + "/Library/Containers/com.docker.docker/Data/vms/0/data": 12 * gb, docker: 12 * gb,
            home + "/Downloads": 5 * gb, home + "/Documents": 25 * gb,
        ])
        let b = sample(1, free: 92 * gb, folders: [
            home: 67 * gb, home + "/Library": 36 * gb, home + "/Library/Containers": 26 * gb,
            home + "/Library/Containers/com.docker.docker": 18 * gb, home + "/Library/Containers/com.docker.docker/Data": 18 * gb,
            home + "/Library/Containers/com.docker.docker/Data/vms": 18 * gb, home + "/Library/Containers/com.docker.docker/Data/vms/0": 18 * gb,
            home + "/Library/Containers/com.docker.docker/Data/vms/0/data": 18 * gb, docker: 18 * gb,
            home + "/Downloads": 6 * gb, home + "/Documents": 25 * gb,
        ])
        let c = try #require(DiskHistoryAnalysis.compare(a, b, home: home))
        #expect(c.freeLost == 8 * gb)
        #expect(c.changes.first?.path == docker)
        #expect(c.changes.first?.name == "Docker disk image")
        #expect(c.changes.first?.bytes == 6 * gb)
        #expect(c.changes.contains { $0.path == home + "/Downloads" && $0.bytes == gb })
        // 7 GB measured in folders, 8 GB of free space lost: 1 GB is not explained.
        #expect(c.unexplained == gb)
        let rows = c.rows(limit: 8, home: home)
        #expect(rows.reduce(0) { $0 + $1.bytes } == c.freeLost)
        #expect(c.headline(losing: true) == "Docker disk image")
    }

    @Test func comparisonOnlyUsesRootsBothSamplesCover() throws {
        let a = sample(0, free: 50 * gb, folders: ["/": 300 * gb, home: 100 * gb, "/Applications": 40 * gb], roots: ["/"])
        let b = sample(1, free: 48 * gb, folders: [home: 102 * gb, "/Library": 9 * gb], roots: [home, "/Library"])
        let c = try #require(DiskHistoryAnalysis.compare(a, b, home: home))
        #expect(c.changes.map(\.path) == [home])
        #expect(c.unexplained == 0)
        #expect(DiskHistoryAnalysis.compare(a, sample(2, free: 1), home: home) == nil)
    }

    @Test func spreadOutGrowthStaysOnTheParentWithRest() throws {
        let a = sample(0, free: 10 * gb, folders: [home: 10 * gb, home + "/Caches": 2 * gb, home + "/Caches/A": 1 * gb])
        let b = sample(1, free: 9 * gb, folders: [home: 11 * gb, home + "/Caches": 3 * gb, home + "/Caches/A": 1_400_000_000])
        let c = try #require(DiskHistoryAnalysis.compare(a, b, home: home))
        #expect(c.changes.contains { $0.path == home + "/Caches/A" && $0.bytes == 400_000_000 })
        #expect(c.changes.contains { $0.kind == .rest && $0.bytes == 600_000_000 && $0.name == "Other in Caches" })
    }

    @Test func limitedMergesTheTail() {
        let changes = (1...10).map { DiskChange(id: "\($0)", path: "/p\($0)", name: "p\($0)", bytes: Int64($0) * gb, kind: .item) }
        let rows = DiskHistoryAnalysis.limited(changes, limit: 4)
        #expect(rows.count == 4)
        #expect(rows.last?.kind == .merged)
        #expect(rows.reduce(0) { $0 + $1.bytes } == changes.reduce(0) { $0 + $1.bytes })
    }

    @Test func policyRecordsCheaplyAndChecksFoldersOnPower() {
        let now = Date()
        #expect(DiskHistoryPolicy.needsFreeSample(last: nil, now: now))
        #expect(!DiskHistoryPolicy.needsFreeSample(last: now.addingTimeInterval(-600), now: now))
        #expect(DiskHistoryPolicy.needsFreeSample(last: now.addingTimeInterval(-3600), now: now))
        let day = DiskSample(date: now.addingTimeInterval(-21 * 3600), free: 100 * gb, purgeable: 0, total: 0, folders: [:], roots: [home])
        #expect(DiskHistoryPolicy.needsFolderCheck(lastFolder: day, freeNow: 100 * gb, onBattery: false, now: now))
        #expect(!DiskHistoryPolicy.needsFolderCheck(lastFolder: day, freeNow: 100 * gb, onBattery: true, now: now))
        #expect(DiskHistoryPolicy.needsFolderCheck(lastFolder: day, freeNow: 94 * gb, onBattery: true, now: now))
        let recent = DiskSample(date: now.addingTimeInterval(-2 * 3600), free: 100 * gb, purgeable: 0, total: 0, folders: [:], roots: [home])
        #expect(!DiskHistoryPolicy.needsFolderCheck(lastFolder: recent, freeNow: 99 * gb, onBattery: false, now: now))
        #expect(DiskHistoryPolicy.needsFolderCheck(lastFolder: recent, freeNow: 97 * gb, onBattery: false, now: now))
        #expect(!DiskHistoryPolicy.needsFolderCheck(lastFolder: nil, freeNow: 0, onBattery: true, now: now))
    }

    @Test func pruneThinsOldSamples() {
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        var samples: [DiskSample] = []
        for hour in 0..<(200 * 24) {
            let date = now.addingTimeInterval(-Double(hour) * 3600)
            let isFolder = hour % 24 == 3
            samples.append(DiskSample(date: date, free: 1, purgeable: 0, total: 1, folders: isFolder ? ["/": 1] : nil, roots: isFolder ? ["/"] : nil))
        }
        let kept = DiskHistoryPolicy.prune(samples, now: now)
        #expect(kept.count < samples.count / 5)
        // The last 14 days are untouched.
        #expect(kept.filter { $0.date >= now.addingTimeInterval(-14 * 86_400) }.count == samples.filter { $0.date >= now.addingTimeInterval(-14 * 86_400) }.count)
        // Folder samples older than 120 days: about one per week.
        let oldFolders = kept.filter { $0.hasFolders && $0.date < now.addingTimeInterval(-120 * 86_400) }
        #expect(oldFolders.count >= 10 && oldFolders.count <= 13)
        #expect(kept == kept.sorted { $0.date < $1.date })
    }

    @Test func storeRoundTripsAndSkipsDamagedLines() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dh-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = JSONLDiskHistoryStore(fileURL: dir.appendingPathComponent("h.jsonl"))
        #expect(store.load().isEmpty)
        store.append(sample(1, free: 5))
        store.append(sample(0, free: 7, folders: [home: 3]))
        let handle = try FileHandle(forWritingTo: store.fileURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{broken\n".utf8))
        try handle.close()
        let loaded = store.load()
        #expect(loaded.map(\.free) == [7, 5])
        #expect(loaded.first?.folders?[home] == 3)
        store.replaceAll([loaded[1]])
        #expect(store.load().count == 1)
    }

    @Test func folderSizesFromATree() {
        let root = WalkedNode(name: "t", kind: .directory, size: 900_000_000, itemCount: 3, modified: nil, children: [
            WalkedNode(name: "Big", kind: .directory, size: 700_000_000, itemCount: 2, modified: nil, children: [
                WalkedNode(name: "movie.mov", kind: .file, size: 600_000_000, itemCount: 1, modified: nil),
                WalkedNode(name: DiskTree.smallFilesName, kind: .smallFiles, size: 100_000_000, itemCount: 1, modified: nil),
            ]),
            WalkedNode(name: "Small", kind: .directory, size: 50_000_000, itemCount: 1, modified: nil),
            WalkedNode(name: "Photos.photoslibrary", kind: .package, size: 150_000_000, itemCount: 1, modified: nil),
        ])
        let tree = DiskTree(root: root, rootPath: home)
        let sizes = FolderSizes.collect(tree)
        #expect(sizes[home] == 900_000_000)
        #expect(sizes[home + "/Big"] == 700_000_000)
        #expect(sizes[home + "/Big/movie.mov"] == 600_000_000)
        #expect(sizes[home + "/Small"] == nil)
        #expect(sizes[home + "/Photos.photoslibrary"] == 150_000_000)
        #expect(sizes.count == 4)
        let s = FolderSizes.sample(trees: [tree, DiskTree(root: root, rootPath: home + "/Big")],
                                   volume: VolumeUsage(name: "HD", totalBytes: 10, availableBytes: 4, purgeableBytes: 1), source: "spaceMap")
        #expect(s.roots == [home])
        #expect(s.free == 4)
    }

    @Test func friendlyNames() {
        #expect(DiskHistoryNames.name(for: home + "/Library/Developer/CoreSimulator", home: home) == "iOS simulators")
        #expect(DiskHistoryNames.name(for: home + "/Library/Containers/com.docker.docker/Data/vms/0/data", home: home) == "Docker")
        #expect(DiskHistoryNames.name(for: home + "/Library/Caches/com.apple.Safari", home: home) == "Safari")
        #expect(DiskHistoryNames.name(for: home + "/Library/Caches/com.spotify.client", home: home) == "Spotify")
        #expect(DiskHistoryNames.name(for: "/Applications/Xcode.app", home: home) == "Xcode")
        #expect(DiskHistoryNames.name(for: home + "/Pictures/Photos Library.photoslibrary", home: home) == "Photos Library")
        #expect(DiskHistoryNames.name(for: home, home: home) == "Home folder")
        #expect(DiskHistoryNames.name(for: home + "/Library", home: home) == "Library")
    }

    @Test func demoTimelineFindsTheStory() throws {
        let now = Date()
        let samples = DiskHistoryDemo.samples(home: home, now: now)
        let quarter = try #require(DiskHistoryAnalysis.timeline(samples, period: .quarter, live: nil, home: home, now: now))
        #expect(quarter.events.count >= 6)
        #expect(quarter.endFree == samples.last?.free)
        #expect(!quarter.isPartial)
        let month = try #require(DiskHistoryAnalysis.timeline(samples, period: .month, live: nil, home: home, now: now))
        #expect(month.events.contains { $0.title.contains("Docker") && $0.freeChange < 0 })
        #expect(month.events.contains { $0.title.contains("iOS simulators") })
        #expect(month.events.contains { $0.freeChange > 0 })
        let c = try #require(month.comparison)
        #expect(c.changes.first?.name == "Docker disk image")
        // The rows add up to the free space lost between the two folder checks.
        let rows = c.rows(limit: 7, home: home)
        #expect(abs(rows.reduce(0) { $0 + $1.bytes } - c.freeLost) < 1000)
        #expect(month.daysUntilFull != nil)
        // The feed alternates events and quiet runs, newest first.
        let firstEvent = month.feed.compactMap { if case let .event(e) = $0 { e } else { nil } }.first
        #expect(firstEvent?.title.contains("iPhone") == true)
        #expect(month.feed.contains { if case .quiet = $0 { true } else { false } })
        let week = try #require(DiskHistoryAnalysis.timeline(samples, period: .week, live: nil, home: home, now: now))
        #expect(week.days.count >= 7)
    }

    @Test func shortHistoryIsPartialAndHasNoPace() throws {
        let now = Date()
        let samples = [DiskSample(date: now.addingTimeInterval(-3600), free: 10 * gb, purgeable: 0, total: 100 * gb)]
        let live = DiskSample(date: now, free: 9 * gb, purgeable: 0, total: 100 * gb)
        let t = try #require(DiskHistoryAnalysis.timeline(samples, period: .month, live: live, home: home, now: now))
        #expect(t.isPartial)
        #expect(t.points.count == 2)
        #expect(t.daysUntilFull == nil)
        #expect(t.comparison == nil)
    }
}
