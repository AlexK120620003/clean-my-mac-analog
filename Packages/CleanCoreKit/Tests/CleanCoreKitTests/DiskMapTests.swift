import Foundation
import Testing
@testable import CleanCoreKit

/// Reader with explicit devices and inodes, for volume, hard link and loop cases.
private struct FakeReader: DirectoryReader {
    var entries: [String: [DiskEntry]]
    var roots: [String: DiskEntry]
    var denied: Set<String> = []

    func entry(atPath path: String) throws -> DiskEntry {
        guard let e = roots[path] else { throw FileSystemError.notFound(path) }
        return e
    }

    func entries(inDirectory path: String) throws -> [DiskEntry] {
        if denied.contains(path) { throw FileSystemError.permissionDenied(path) }
        return entries[path] ?? []
    }
}

private func dir(_ name: String, dev: Int64 = 1, ino: UInt64, trigger: Bool = false) -> DiskEntry {
    DiskEntry(name: name, kind: .directory, allocatedSize: 0, modified: nil, device: dev, inode: ino, isMountTrigger: trigger)
}

private func file(_ name: String, _ size: Int64, dev: Int64 = 1, ino: UInt64, links: UInt32 = 1, modified: Date? = nil) -> DiskEntry {
    DiskEntry(name: name, kind: .file, allocatedSize: size, modified: modified, device: dev, inode: ino, linkCount: links)
}

@Suite("DiskWalker")
struct DiskWalkerTests {
    @Test func sumsSizesAndMergesSmallFiles() async throws {
        let fs = InMemoryFileSystem(home: "/Users/t")
        fs.addFile("/Users/t/Movies/big.mov", size: 4_000_000)
        fs.addFile("/Users/t/Movies/a.txt", size: 100)
        fs.addFile("/Users/t/Movies/b.txt", size: 200)
        fs.addFile("/Users/t/Documents/Archive/x.zip", size: 2_000_000)
        fs.addDirectory("/Users/t/Library/Mail", readable: false)
        let walker = DiskWalker(reader: FileSystemDirectoryReader(fileSystem: fs), options: WalkOptions(keepFilesAbove: 1_000_000))

        let summary = try await walker.walk("/Users/t")

        #expect(summary.root.size == 6_000_300)
        #expect(summary.root.itemCount == 4)
        #expect(summary.inaccessible == ["/Users/t/Library/Mail"])
        let movies = try #require(summary.root.children.first { $0.name == "Movies" })
        #expect(movies.children.count == 2)
        let small = try #require(movies.children.first { $0.kind == .smallFiles })
        #expect(small.size == 300)
        #expect(small.itemCount == 2)
        let library = try #require(summary.root.children.first { $0.name == "Library" })
        #expect(library.children.first?.kind == .noAccess)
    }

    @Test func countsHardLinksOnceAndStaysOnVolume() async throws {
        let reader = FakeReader(
            entries: [
                "/r": [dir("a", ino: 2), dir("b", ino: 3), dir("mnt", dev: 9, ino: 4), dir("auto", ino: 5, trigger: true), dir("skip", ino: 6)],
                "/r/a": [file("one", 1000, ino: 10, links: 2), file("solo", 50, ino: 12)],
                "/r/b": [file("two", 1000, ino: 10, links: 2)],
                "/r/mnt": [file("other-volume", 9999, dev: 9, ino: 20)],
                "/r/auto": [file("never", 9999, ino: 21)],
                "/r/skip": [file("excluded", 9999, ino: 22)],
            ],
            roots: ["/r": dir("r", ino: 1)]
        )
        let walker = DiskWalker(reader: reader, options: WalkOptions(excludedPaths: ["/r/skip"], keepFilesAbove: 0))

        let summary = try await walker.walk("/r")

        #expect(summary.root.size == 1050)
        #expect(summary.root.itemCount == 3)
        #expect(Set(summary.root.children.map(\.name)) == ["a", "b"])
    }

    @Test func allowedDevicesJoinVolumes() async throws {
        // macOS: "/" (System volume) and firmlinked folders on the Data volume.
        let reader = FakeReader(
            entries: ["/": [dir("Users", dev: 2, ino: 2), dir("System", dev: 1, ino: 3)],
                      "/Users": [file("u", 10, dev: 2, ino: 10)],
                      "/System": [file("s", 5, dev: 1, ino: 11)]],
            roots: ["/": dir("/", dev: 1, ino: 1)]
        )
        let narrow = try await DiskWalker(reader: reader).walk("/")
        #expect(narrow.root.size == 5)
        let joined = try await DiskWalker(reader: reader, options: WalkOptions(allowedDevices: [2])).walk("/")
        #expect(joined.root.size == 15)
    }

    @Test func entersEachDirectoryOnce() async throws {
        // The same directory reachable twice (firmlink or bind mount) is walked once.
        let reader = FakeReader(
            entries: ["/r": [dir("x", ino: 7), dir("alias", ino: 7)],
                      "/r/x": [file("f", 100, ino: 10)],
                      "/r/alias": [file("f", 100, ino: 10)]],
            roots: ["/r": dir("r", ino: 1)]
        )
        let summary = try await DiskWalker(reader: reader).walk("/r")
        #expect(summary.root.size == 100)
        #expect(summary.root.children.count == 1)
    }

    @Test func packagesBecomeSingleFiles() async throws {
        let fs = InMemoryFileSystem(home: "/Users/t")
        fs.addFile("/Users/t/Parallels/Windows 11.pvm/disk.hdd", size: 60_000_000)
        fs.addFile("/Users/t/Parallels/Windows 11.pvm/config.pvs", size: 1_000)
        fs.addFile("/Users/t/Movies/clip.mov", size: 70_000_000)
        let found = Collector()
        let walker = DiskWalker(reader: FileSystemDirectoryReader(fileSystem: fs), options: WalkOptions(packagesAsFiles: true))

        let summary = try await walker.walk("/Users/t", onFile: { found.add($0) })

        let names = found.files.map(\.entry.name).sorted()
        #expect(names == ["Windows 11.pvm", "clip.mov"])
        let pvm = try #require(found.files.first { $0.isPackage })
        #expect(pvm.countedSize == 60_001_000)
        #expect(pvm.path == "/Users/t/Parallels/Windows 11.pvm")
        let parallels = try #require(summary.root.children.first { $0.name == "Parallels" })
        #expect(parallels.children.first?.kind == .package)
        #expect(parallels.children.first?.children.isEmpty == true)
    }

    @Test func reportsProgressWithFinishedTopLevel() async throws {
        let fs = FakeHome.make(home: "/Users/alex")
        let progress = Collector()
        let summary = try await DiskWalker(reader: FileSystemDirectoryReader(fileSystem: fs), options: WalkOptions(expectedBytes: 1))
            .walk("/Users/alex", onProgress: { progress.add($0) })
        let last = try #require(progress.progress.last)
        #expect(last.bytesVisited == summary.root.size)
        #expect(last.fraction == 0.99)
        #expect(Set(last.finishedTopLevel.map(\.name)).isSuperset(of: ["Library", "Documents", "Movies"]))
    }

    @Test func cancellationStopsTheWalk() async throws {
        let fs = FakeHome.make(home: "/Users/alex")
        let task = Task {
            // Cancel from inside so the test does not race the walk.
            withUnsafeCurrentTask { $0?.cancel() }
            return try await DiskWalker(reader: FileSystemDirectoryReader(fileSystem: fs)).walk("/Users/alex")
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func posixReaderOnRealDirectory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cadt-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("sub"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let a = root.appendingPathComponent("a.bin")
        try Data(count: 200_000).write(to: a)
        try fm.linkItem(at: a, to: root.appendingPathComponent("sub/a-link.bin"))
        try Data(count: 50_000).write(to: root.appendingPathComponent("sub/b.bin"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("sub/loop"), withDestinationURL: root)

        let reader = PosixDirectoryReader()
        let top = try reader.entries(inDirectory: root.path)
        let aEntry = try #require(top.first { $0.name == "a.bin" })
        #expect(aEntry.kind == .file)
        #expect(aEntry.linkCount == 2)
        let sub = try reader.entries(inDirectory: root.appendingPathComponent("sub").path)
        #expect(sub.first { $0.name == "loop" }?.kind == .symlink)
        let bSize = try #require(sub.first { $0.name == "b.bin" }).allocatedSize
        let loopSize = try #require(sub.first { $0.name == "loop" }).allocatedSize

        let summary = try await DiskWalker(reader: reader).walk(root.path)
        #expect(summary.root.size == aEntry.allocatedSize + bSize + loopSize)
        #expect(summary.root.itemCount == 4)
        #expect(throws: FileSystemError.self) { try reader.entries(inDirectory: root.appendingPathComponent("missing").path) }
    }
}

@Suite("DiskTree")
struct DiskTreeTests {
    func sampleTree() -> DiskTree {
        let root = WalkedNode(name: "t", kind: .directory, size: 600, itemCount: 6, modified: nil, children: [
            WalkedNode(name: "Small", kind: .directory, size: 100, itemCount: 1, modified: nil, children: [
                WalkedNode(name: "s.txt", kind: .file, size: 100, itemCount: 1, modified: nil),
            ]),
            WalkedNode(name: "Big", kind: .directory, size: 500, itemCount: 5, modified: nil, children: [
                WalkedNode(name: "a.mov", kind: .file, size: 300, itemCount: 1, modified: Date(timeIntervalSince1970: 1_000)),
                WalkedNode(name: DiskTree.smallFilesName, kind: .smallFiles, size: 50, itemCount: 3, modified: nil),
                WalkedNode(name: "Inner", kind: .directory, size: 150, itemCount: 1, modified: nil, children: [
                    WalkedNode(name: "b.zip", kind: .file, size: 150, itemCount: 1, modified: nil),
                ]),
            ]),
        ])
        return DiskTree(root: root, rootPath: "/Users/t/")
    }

    @Test func flattensSortedAndContiguous() {
        let tree = sampleTree()
        #expect(tree.nodes.count == 8)
        #expect(tree.rootPath == "/Users/t")
        let top = tree.children(of: 0)
        #expect(top.map { tree[$0].name } == ["Big", "Small"])
        let big = top[0]
        #expect(tree.children(of: big).map { tree[$0].name } == ["a.mov", "Inner", DiskTree.smallFilesName])
        for (i, node) in tree.nodes.enumerated() where node.childCount > 0 {
            for c in Int(node.firstChild)..<Int(node.firstChild + node.childCount) {
                #expect(tree.parent(of: c) == i)
            }
        }
    }

    @Test func pathsRoundTrip() throws {
        let tree = sampleTree()
        let inner = try #require(tree.index(ofPath: "/Users/t/Big/Inner/b.zip"))
        #expect(tree[inner].name == "b.zip")
        #expect(tree.path(of: inner) == "/Users/t/Big/Inner/b.zip")
        #expect(tree.ancestry(of: inner).map { tree[$0].name } == ["t", "Big", "Inner", "b.zip"])
        let small = try #require(tree.children(of: tree.index(ofPath: "/Users/t/Big")!).first { tree[$0].kind == .smallFiles })
        #expect(tree.path(of: small) == "/Users/t/Big")
        #expect(tree.index(ofPath: "/Users/t/Nope") == nil)
        #expect(tree.index(ofPath: "/Users/other") == nil)
        #expect(tree.index(ofPath: "/Users/t") == 0)
    }

    @Test func markRemovedUpdatesAncestors() throws {
        var tree = sampleTree()
        let movie = try #require(tree.index(ofPath: "/Users/t/Big/a.mov"))
        let inner = try #require(tree.index(ofPath: "/Users/t/Big/Inner"))
        let insideInner = try #require(tree.index(ofPath: "/Users/t/Big/Inner/b.zip"))
        tree.markRemoved([movie, inner, insideInner, 0])
        #expect(tree.totalSize == 150)
        #expect(tree.root.itemCount == 4)
        let big = try #require(tree.index(ofPath: "/Users/t/Big"))
        #expect(tree[big].size == 50)
        #expect(tree.children(of: big).map { tree[$0].name } == [DiskTree.smallFilesName])
        // Sorting follows the new sizes.
        #expect(tree.children(of: 0).map { tree[$0].name } == ["Small", "Big"])
    }

    @Test func codecRoundTrip() throws {
        let tree = sampleTree()
        let decoded = try DiskTreeCodec.decode(DiskTreeCodec.encode(tree))
        #expect(decoded.nodes == tree.nodes)
        #expect(decoded.rootPath == tree.rootPath)
        #expect(throws: (any Error).self) { try DiskTreeCodec.decode(Data("nope".utf8)) }
        var corrupt = DiskTreeCodec.encode(tree)
        corrupt.removeLast(10)
        #expect(throws: (any Error).self) { try DiskTreeCodec.decode(corrupt) }
    }

    @Test func cacheSavesAndLoads() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cadt-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = DiskTreeCache(directory: dir)
        #expect(cache.load(root: "/Users/t") == nil)
        try cache.save(sampleTree())
        let loaded = try #require(cache.load(root: "/Users/t/"))
        #expect(loaded.totalSize == 600)
        #expect(cache.load(root: "/Users/other") == nil)
    }

    @Test func serviceStreamsAndCaches() async throws {
        let fs = FakeHome.make(home: "/Users/alex")
        let services = DiskServices.inMemory(fs)
        let root = URL(fileURLWithPath: "/Users/alex")
        #expect(services.tree.cachedTree(root: root) == nil)
        var finished: DiskTree?
        for try await event in services.tree.scan(root: root) {
            if case let .finished(tree) = event { finished = tree }
        }
        let tree = try #require(finished)
        #expect(tree.totalSize > 50_000_000_000)
        #expect(tree.inaccessible == ["/Users/alex/Library/Mail"])
        #expect(services.tree.cachedTree(root: root)?.totalSize == tree.totalSize)
    }
}

@Suite("Large & Old Files")
struct LargeFilesTests {
    @Test func classifiesKinds() {
        #expect(LargeFileKind.classify("Screen Recording.MOV") == .video)
        #expect(LargeFileKind.classify("Xcode_26.1.xip") == .archive)
        #expect(LargeFileKind.classify("Screenshot 2026-11-29.PNG") == .image)
        #expect(LargeFileKind.classify("IMG_0001.heic") == .image)
        #expect(LargeFileKind.classify("ubuntu.iso") == .diskImage)
        #expect(LargeFileKind.classify("Windows 11.pvm") == .diskImage)
        #expect(LargeFileKind.classify("report.pbix") == .document)
        #expect(LargeFileKind.classify("weights.safetensors") == .other)
        #expect(LargeFileKind.classify(".hidden") == .other)
    }

    @Test func scansHomeWithoutLibraryOrTrash() async throws {
        let now = Date()
        let fs = FakeHome.make(home: "/Users/alex", now: now)
        fs.addFile("/Users/alex/Parallels/Win.pvm/disk.hdd", size: 64_000_000_000, modified: now.addingTimeInterval(-400 * 86_400))
        fs.addFile("/Users/alex/Pictures/Photos Library.photoslibrary/originals/x.heic", size: 900_000_000)
        let scanner = LargeFilesScanner(services: .inMemory(fs), home: "/Users/alex")

        let result = try await scanner.scanToCompletion(options: ScanOptions(now: now))

        let names = result.items.map(\.url.lastPathComponent)
        #expect(names == ["Win.pvm", "Screen Recording 2026-03-11.mov", "Diploma_draft_final_v7.docx"])
        #expect(result.items.allSatisfy { $0.risk == .review && !$0.selectedByDefault && $0.mode == .trash })
        let vm = result.items[0]
        #expect(vm.isDirectory)
        #expect(vm.categoryID == LargeFileKind.diskImage.rawValue)
        #expect(vm.reason.hasPrefix("Not modified for 1 year"))
        #expect(result.inaccessible.isEmpty) // ~/Library (with the unreadable Mail) is not walked
    }

    @Test func respectsExclusionsAndSpotlightDates() async throws {
        let now = Date()
        let fs = FakeHome.make(home: "/Users/alex", now: now)
        let opened = now.addingTimeInterval(-200 * 86_400)
        let services = DiskServices(reader: FileSystemDirectoryReader(fileSystem: fs),
                                    tree: DiskServices.inMemory(fs).tree,
                                    lastUsed: FixedLastUsed(date: opened),
                                    walkOptions: { _ in WalkOptions() })
        let scanner = LargeFilesScanner(services: services, home: "/Users/alex")
        let result = try await scanner.scanToCompletion(options: ScanOptions(exclusions: ["~/Documents"], now: now))
        #expect(result.items.map(\.url.lastPathComponent) == ["Screen Recording 2026-03-11.mov"])
        #expect(result.items[0].lastUsed == opened)
        #expect(result.items[0].reason == "Not opened for 6 months")
    }

    @Test func userFilesPolicy() {
        let fs = FakeHome.make(home: "/Users/alex")
        let policy = SafetyPolicy.userFiles(fileSystem: fs, exclusions: ["~/Movies/Keep"])
        func check(_ p: String, _ mode: RemoveMode = .trash) -> Bool { policy.check(URL(fileURLWithPath: p), mode: mode).isAllowed }
        #expect(check("/Users/alex/Movies/Screen Recording 2026-03-11.mov"))
        #expect(check("/Users/alex/Documents/Diploma_draft_final_v7.docx"))
        #expect(!check("/Users/alex/Movies/Screen Recording 2026-03-11.mov", .delete))
        #expect(!check("/Users/alex/Movies"))
        #expect(!check("/Users/alex/Library/Caches/x"))
        #expect(!check("/Users/alex/.Trash/old-installer.dmg"))
        #expect(!check("/Users/alex/Movies/Keep/a.mov"))
        #expect(!check("/Users/alex/Pictures/Photos Library.photoslibrary/x"))
        #expect(!check("/Applications/Xcode.app"))
    }

    @Test func removalThroughSafeRemover() async throws {
        let fs = FakeHome.make(home: "/Users/alex")
        let result = try await LargeFilesScanner(services: .inMemory(fs), home: "/Users/alex").scanToCompletion()
        let remover = SafeRemover(fileSystem: fs, operations: fs, policy: .userFiles(fileSystem: fs, exclusions: []), log: nil)
        let report = await remover.remove(RemoveRequest(items: result.items, modeOverride: .trash, dryRun: false))
        #expect(report.failed.isEmpty)
        #expect(report.succeeded.count == result.items.count)
        #expect(fs.trashed.contains("/Users/alex/Movies/Screen Recording 2026-03-11.mov"))
        #expect(fs.deleted.isEmpty)
    }
}

private struct FixedLastUsed: LastUsedDateProvider {
    let date: Date
    func lastUsedDate(for url: URL) -> Date? { date }
}

private final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private var _files: [WalkedFile] = []
    private var _progress: [WalkProgress] = []
    func add(_ f: WalkedFile) { lock.lock(); _files.append(f); lock.unlock() }
    func add(_ p: WalkProgress) { lock.lock(); _progress.append(p); lock.unlock() }
    var files: [WalkedFile] { lock.lock(); defer { lock.unlock() }; return _files }
    var progress: [WalkProgress] { lock.lock(); defer { lock.unlock() }; return _progress }
}
