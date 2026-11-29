import Foundation
import Testing
@testable import CleanCoreKit

private let home = "/Users/alex"

private func candidate(_ path: String, _ size: Int64, ino: UInt64, dev: Int64 = 1, modified: Date? = nil) -> DuplicateCandidate {
    DuplicateCandidate(path: path, allocatedSize: size, modified: modified, device: dev, inode: ino)
}

@Suite("XXHash64")
struct XXHash64Tests {
    @Test func matchesReferenceVectors() {
        // Reference values from the C implementation (python-xxhash 3.x).
        #expect(XXHash64.hash([]) == 0xEF46_DB37_51D8_E999)
        #expect(XXHash64.hash(Array("abc".utf8)) == 0x44BC_2CF5_AD77_0999)
        let data = (0..<1000).map { UInt8(($0 * 7 + 3) % 256) }
        #expect(XXHash64.hash(data) == 0x5F23_5FA0_33F1_A3FB)
        #expect(XXHash64.hash(data, seed: 0x9E37_79B9_7F4A_7C15) == 0x442A_CD0A_822E_86F6)
        #expect(XXHash64.hash(Array(data.prefix(37))) == 0xE32E_F638_02F5_A3FD)
    }

    @Test func streamingEqualsOneShot() {
        let data = (0..<5000).map { UInt8(($0 * 31 + 11) % 251) }
        for split in [1, 7, 31, 32, 33, 100, 4999] {
            var h = XXHash64()
            h.update(Array(data[..<split]))
            h.update(Array(data[split...]))
            #expect(h.finalize() == XXHash64.hash(data), "split at \(split)")
        }
    }
}

@Suite("DuplicateFinder")
struct DuplicateFinderTests {
    @Test func groupsIdenticalFilesAndSkipsLookalikes() async throws {
        let reader = InMemoryContentReader(files: [
            "/a/one.bin": .init(size: 200_000, key: "x"),
            "/b/one.bin": .init(size: 200_000, key: "x"),
            "/c/one copy.bin": .init(size: 200_000, key: "x"),
            // Same size, same first and last 16 KB, one byte differs in the middle.
            "/a/take1.mov": .init(size: 500_000, key: "take"),
            "/a/take2.mov": .init(size: 500_000, key: "take", flippedByte: 250_000),
            // Same allocated size, different contents from the first byte.
            "/a/other.bin": .init(size: 200_000, key: "y"),
            // Unique size: never opened.
            "/a/unique.bin": .init(size: 123_456, key: "u"),
        ])
        let finder = DuplicateFinder(reader: reader, concurrency: 3)
        let result = try await finder.find([
            candidate("/a/one.bin", 204_800, ino: 1),
            candidate("/b/one.bin", 204_800, ino: 2),
            candidate("/c/one copy.bin", 204_800, ino: 3),
            candidate("/a/take1.mov", 512_000, ino: 4),
            candidate("/a/take2.mov", 512_000, ino: 5),
            candidate("/a/other.bin", 204_800, ino: 6),
            candidate("/a/unique.bin", 126_976, ino: 7),
        ])

        #expect(result.groups.count == 1)
        let group = try #require(result.groups.first)
        #expect(group.files.map(\.path) == ["/a/one.bin", "/b/one.bin", "/c/one copy.bin"])
        #expect(group.wastedBytes == 2 * 204_800)
        #expect(group.displayName == "one.bin")
        #expect(reader.openCount("/a/unique.bin") == 0)
        // take1/take2 matched on the edges, so both were read again in full and told apart.
        #expect(reader.openCount("/a/take1.mov") == 2)
        #expect(result.unreadable.isEmpty)
    }

    @Test func hardLinksAreNotDuplicates() async throws {
        let reader = InMemoryContentReader(files: [
            "/a/f": .init(size: 50_000, key: "k"),
            "/b/f": .init(size: 50_000, key: "k"),
        ])
        let result = try await DuplicateFinder(reader: reader).find([
            candidate("/a/f", 53_248, ino: 9),
            candidate("/b/f", 53_248, ino: 9),
        ])
        #expect(result.groups.isEmpty)
        #expect(reader.openCount("/a/f") == 0)
    }

    @Test func smallFilesAreHashedOnce() async throws {
        let reader = InMemoryContentReader(files: [
            "/a/s": .init(size: 20_000, key: "k"),
            "/b/s": .init(size: 20_000, key: "k"),
        ])
        let result = try await DuplicateFinder(reader: reader).find([
            candidate("/a/s", 20_480, ino: 1),
            candidate("/b/s", 20_480, ino: 2),
        ])
        #expect(result.groups.count == 1)
        #expect(reader.openCount("/a/s") == 1)
    }

    @Test func unreadableFilesAreReported() async throws {
        let reader = InMemoryContentReader(files: ["/a/f": .init(size: 50_000, key: "k")])
        let result = try await DuplicateFinder(reader: reader).find([
            candidate("/a/f", 53_248, ino: 1),
            candidate("/b/gone", 53_248, ino: 2),
        ])
        #expect(result.groups.isEmpty)
        #expect(result.unreadable == ["/b/gone"])
    }

    @Test func realFilesOnDisk() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wp7-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var bytes = (0..<300_000).map { UInt8(($0 * 13 + 5) % 256) }
        let a = dir.appendingPathComponent("a.bin"), b = dir.appendingPathComponent("b.bin"), c = dir.appendingPathComponent("c.bin")
        try Data(bytes).write(to: a)
        try Data(bytes).write(to: b)
        bytes[150_000] ^= 0xFF
        try Data(bytes).write(to: c)
        let link = dir.appendingPathComponent("link.bin")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: a)

        let reader = POSIXFileContentReader()
        #expect(throws: (any Error).self) { try reader.open(link.path) }
        let result = try await DuplicateFinder(reader: reader, bufferSize: 64 * 1024).find([
            candidate(a.path, 300_000, ino: 1), candidate(b.path, 300_000, ino: 2), candidate(c.path, 300_000, ino: 3),
        ])
        #expect(result.groups.count == 1)
        #expect(result.groups.first?.files.map(\.path) == [a.path, b.path])
        #expect(result.groups.first?.logicalSize == 300_000)
    }
}

@Suite("DuplicateScanner")
struct DuplicateScannerTests {
    @Test func findsDemoDuplicates() async throws {
        let fs = FakeHome.makeWithJunk(home: home)
        let reader = FakeHome.addDuplicates(to: fs, home: home)
        fs.addFile(home + "/Developer/app/node_modules/lib/logo.png", size: 3_000_000)
        reader.set(home + "/Developer/app/node_modules/lib/logo.png", .init(size: 3_000, key: "hero"))
        let scanner = DuplicateScanner(disk: .inMemory(fs), reader: reader, home: home)

        var result: DuplicateScanResult?
        for try await event in scanner.scan(options: DuplicateScanOptions(root: home)) {
            if case let .finished(r) = event { result = r }
        }
        let groups = try #require(result).groups
        let names = Set(groups.map(\.displayName))
        #expect(names == ["IMG_4120.HEIC", "ubuntu-24.04-desktop-arm64.iso", "Diploma_draft_final_v7.docx",
                          "brand-assets.zip", "invoice-2026-10.pdf", "hero.png"])
        // Largest waste first.
        #expect(groups.first?.displayName == "ubuntu-24.04-desktop-arm64.iso")
        let hero = try #require(groups.first { $0.displayName == "hero.png" })
        #expect(hero.files.count == 2, "node_modules is never entered")
        #expect(hero.files.first { $0.path.contains("/Developer/site/") }?.inCodeProject == true)
        #expect(hero.files.first { $0.path.contains("/Downloads/") }?.inCodeProject == false)
        // The Diploma file from FakeHome.make() has the same size but other contents.
        let diploma = try #require(groups.first { $0.displayName == "Diploma_draft_final_v7.docx" })
        #expect(diploma.files.count == 3)
        #expect(!diploma.files.contains { $0.path == home + "/Documents/Diploma_draft_final_v7.docx" })
    }

    @Test func scansAChosenFolderOnly() async throws {
        let fs = FakeHome.makeWithJunk(home: home)
        let reader = FakeHome.addDuplicates(to: fs, home: home)
        let scanner = DuplicateScanner(disk: .inMemory(fs), reader: reader, home: home)
        var result: DuplicateScanResult?
        for try await event in scanner.scan(options: DuplicateScanOptions(root: home + "/Documents")) {
            if case let .finished(r) = event { result = r }
        }
        #expect(try #require(result).groups.isEmpty, "every group has a copy outside Documents")
    }
}

@Suite("Duplicate selection")
struct DuplicateSelectionTests {
    private let day: TimeInterval = 86_400

    private func file(_ rel: String, ageDays: Double, project: Bool = false) -> DuplicateFile {
        DuplicateFile(path: home + "/" + rel, allocatedSize: 1000, logicalSize: 900,
                      modified: Date(timeIntervalSince1970: 1_800_000_000 - ageDays * day), inCodeProject: project)
    }

    @Test func looksLikeCopy() {
        #expect(DuplicateSelection.looksLikeCopy("report copy.pdf"))
        #expect(DuplicateSelection.looksLikeCopy("report copy 2.pdf"))
        #expect(DuplicateSelection.looksLikeCopy("report (1).pdf"))
        #expect(DuplicateSelection.looksLikeCopy("Copy of report.pdf"))
        #expect(!DuplicateSelection.looksLikeCopy("report.pdf"))
        #expect(!DuplicateSelection.looksLikeCopy("copyright.txt"))
        #expect(!DuplicateSelection.looksLikeCopy("Budget (draft).xlsx"))
        #expect(!DuplicateSelection.looksLikeCopy("photo (2024).jpg"))
    }

    @Test func smartRuleKeepsTheOriginal() {
        let group = DuplicateGroup(id: "g", logicalSize: 900, files: [
            file("Downloads/IMG_4120.HEIC", ageDays: 88),
            file("Desktop/To sort/IMG_4120 copy.HEIC", ageDays: 30),
            file("Pictures/Export/IMG_4120.HEIC", ageDays: 90),
        ])
        let keeper = DuplicateSelection.keeperIndex(in: group, rule: .smart, home: home)
        #expect(group.files[keeper].path.hasSuffix("Pictures/Export/IMG_4120.HEIC"))
        let newest = DuplicateSelection.keeperIndex(in: group, rule: .newest, home: home)
        #expect(group.files[newest].path.contains("To sort"))
        let oldest = DuplicateSelection.keeperIndex(in: group, rule: .oldest, home: home)
        #expect(group.files[oldest].path.contains("Pictures"))
        let folder = DuplicateSelection.keeperIndex(in: group, rule: .inFolder(home + "/Downloads"), home: home)
        #expect(group.files[folder].path.contains("Downloads"))
        let missing = DuplicateSelection.keeperIndex(in: group, rule: .inFolder(home + "/Music"), home: home)
        #expect(missing == keeper, "no copy in the folder: falls back to smart")
    }

    @Test func codeProjectCopiesAreKeptAndNeverSelected() {
        let group = DuplicateGroup(id: "g", logicalSize: 900, files: [
            file("Developer/site/assets/hero.png", ageDays: 70, project: true),
            file("Downloads/hero.png", ageDays: 72),
        ])
        #expect(group.files[DuplicateSelection.keeperIndex(in: group, rule: .oldest, home: home)].inCodeProject)
        let selected = DuplicateSelection.autoSelect([group], rule: .smart, home: home) { _ in true }
        #expect(selected == [home + "/Downloads/hero.png"])

        let both = DuplicateGroup(id: "h", logicalSize: 900, files: [
            file("Developer/a/x.png", ageDays: 1, project: true),
            file("Developer/b/x.png", ageDays: 2, project: true),
        ])
        #expect(DuplicateSelection.autoSelect([both], rule: .smart, home: home) { _ in true }.isEmpty)
    }

    @Test func autoSelectNeverTakesEveryCopy() {
        let group = DuplicateGroup(id: "g", logicalSize: 900, files: [
            file("Downloads/a.zip", ageDays: 3), file("Documents/a.zip", ageDays: 2), file("Desktop/a.zip", ageDays: 1),
        ])
        for rule in [KeepRule.smart, .newest, .oldest, .inFolder(home + "/Desktop")] {
            let selected = DuplicateSelection.autoSelect([group], rule: rule, home: home) { _ in true }
            #expect(selected.count == 2)
            let keeper = group.files[DuplicateSelection.keeperIndex(in: group, rule: rule, home: home)]
            #expect(!selected.contains(keeper.path))
        }
        let blocked = DuplicateSelection.autoSelect([group], rule: .smart, home: home) { !$0.path.contains("Desktop") }
        #expect(blocked == [home + "/Downloads/a.zip"])
    }
}

@Suite("DuplicateRemovalPlan")
struct DuplicateRemovalPlanTests {
    static let paths = ["/Users/alex/Documents/a.pdf", "/Users/alex/Downloads/a.pdf", "/Users/alex/Desktop/a.pdf"]

    private func setup() -> (DuplicateGroup, InMemoryContentReader) {
        let modified = Date(timeIntervalSince1970: 1_700_000_000)
        let reader = InMemoryContentReader(files: [
            "/Users/alex/Documents/a.pdf": .init(size: 900, key: "k", modified: modified),
            "/Users/alex/Downloads/a.pdf": .init(size: 900, key: "k", modified: modified),
            "/Users/alex/Desktop/a.pdf": .init(size: 900, key: "k", modified: modified),
        ])
        let files = Self.paths.map {
            DuplicateFile(path: $0, allocatedSize: 4096, logicalSize: 900, modified: modified)
        }
        return (DuplicateGroup(id: "g", logicalSize: 900, files: files), reader)
    }

    @Test func removesSelectedCopiesOnly() {
        let (group, reader) = setup()
        let plan = DuplicateRemovalPlan.make(groups: [group], selection: ["/Users/alex/Downloads/a.pdf", "/Users/alex/Desktop/a.pdf"],
                                             reader: reader, home: home)
        #expect(plan.items.map(\.url.path).sorted() == ["/Users/alex/Desktop/a.pdf", "/Users/alex/Downloads/a.pdf"])
        #expect(plan.items.allSatisfy { $0.mode == .trash && $0.moduleID == .duplicates })
        #expect(plan.items.first?.reason == "Identical to ~/Documents/a.pdf")
        #expect(plan.bytes == 8192)
        #expect(plan.skipped.isEmpty)
    }

    @Test func neverRemovesEveryCopy() {
        let (group, reader) = setup()
        let plan = DuplicateRemovalPlan.make(groups: [group], selection: Set(group.files.map(\.path)), reader: reader, home: home)
        #expect(plan.items.isEmpty)
        #expect(plan.skipped.count == 3)
    }

    @Test func skipsWhenTheKeptCopyChangedOrVanished() {
        let (group, reader) = setup()
        reader.set("/Users/alex/Documents/a.pdf", nil)
        let plan = DuplicateRemovalPlan.make(groups: [group], selection: ["/Users/alex/Downloads/a.pdf", "/Users/alex/Desktop/a.pdf"],
                                             reader: reader, home: home)
        #expect(plan.items.isEmpty)
        #expect(plan.skipped.first?.reason.contains("changed or is gone") == true)
    }

    @Test func skipsCopiesThatChangedSinceTheScan() {
        let (group, reader) = setup()
        reader.set("/Users/alex/Desktop/a.pdf", .init(size: 901, key: "k2"))
        let plan = DuplicateRemovalPlan.make(groups: [group], selection: ["/Users/alex/Downloads/a.pdf", "/Users/alex/Desktop/a.pdf"],
                                             reader: reader, home: home)
        #expect(plan.items.map(\.url.path) == ["/Users/alex/Downloads/a.pdf"])
        #expect(plan.skipped == [.init(path: "/Users/alex/Desktop/a.pdf", reason: "Changed since the scan")])
    }
}

@Suite("Similar photos")
struct SimilarPhotosTests {
    /// Unit vector pointing mostly along `axis`, nudged along `axis + 1` by `nudge`.
    private func vector(_ axis: Int, nudge: Float = 0, dims: Int = 24) -> [Float] {
        var v = [Float](repeating: 0, count: dims)
        v[axis] = 1
        v[(axis + 1) % dims] = nudge
        let norm = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return v.map { $0 / norm }
    }

    private func input(_ name: String, _ v: [Float], sharpness: Double = 100, pixels: (Int, Int) = (4000, 3000),
                       size: Int64 = 3_000_000, day: Double) -> SimilarPhotoGrouper.Input {
        SimilarPhotoGrouper.Input(
            path: "/Users/alex/Pictures/\(name)", allocatedSize: size, modified: Date(timeIntervalSince1970: day * 86_400),
            features: ImageFeatures(vector: v, pixelWidth: pixels.0, pixelHeight: pixels.1, sharpness: sharpness)
        )
    }

    @Test func distanceIsEuclidean() {
        let a: [Float] = (0..<19).map { Float($0) }
        let b: [Float] = (0..<19).map { Float($0) + 1 }
        #expect(abs(SimilarPhotoGrouper.distance(a, b) - Float(19).squareRoot()) < 1e-4)
        #expect(SimilarPhotoGrouper.distance(vector(0), vector(0)) == 0)
    }

    @Test func groupsLookalikesAndPicksTheSharpest() {
        let inputs = [
            input("burst1.jpg", vector(0), sharpness: 80, day: 1),
            input("burst2.jpg", vector(0, nudge: 0.1), sharpness: 240, day: 1),
            input("burst3.jpg", vector(0, nudge: 0.15), sharpness: 120, day: 1),
            input("cat.jpg", vector(5), day: 2),
            input("dog.jpg", vector(9), day: 3),
        ]
        let groups = SimilarPhotoGrouper.group(inputs, threshold: SimilarityLevel.balanced.threshold)
        #expect(groups.count == 1)
        let group = groups[0]
        #expect(Set(group.photos.map(\.name)) == ["burst1.jpg", "burst2.jpg", "burst3.jpg"])
        #expect(group.best.name == "burst2.jpg")
        #expect(group.best.distance == 0)
        #expect(group.extraBytes == 6_000_000)
    }

    @Test func screenshotsOnlyGroupWhenNearlyIdentical() {
        let inputs = [
            input("Screenshot 2026-11-01 at 10.00.png", vector(0), day: 1),
            input("Screenshot 2026-11-01 at 10.05.png", vector(0, nudge: 0.3), day: 1),   // different code, d ≈ 0.29
            input("Screenshot 2026-11-01 at 10.06.png", vector(0, nudge: 0.05), day: 1),  // re-save, d ≈ 0.05
            input("IMG_0001.jpg", vector(0, nudge: 0.02), day: 1),                       // camera photo
        ]
        let groups = SimilarPhotoGrouper.group(inputs, threshold: SimilarityLevel.loose.threshold)
        #expect(groups.count == 1)
        #expect(Set(groups[0].photos.map(\.name)) == ["Screenshot 2026-11-01 at 10.00.png", "Screenshot 2026-11-01 at 10.06.png"])
        #expect(SimilarPhotoGrouper.isScreenshot(path: "/x/diagram.png", features: ImageFeatures(vector: [], pixelWidth: 1, pixelHeight: 1)))
        #expect(!SimilarPhotoGrouper.isScreenshot(path: "/x/IMG_1.HEIC", features: ImageFeatures(vector: [], pixelWidth: 1, pixelHeight: 1)))
    }

    @Test func aChainOfSmallStepsDoesNotMergeEverything() {
        // Each photo is close to the previous one, but the ends are far apart.
        let inputs = (0..<6).map { i in input("p\(i).jpg", vector(0, nudge: Float(i) * 0.25), day: Double(i)) }
        let groups = SimilarPhotoGrouper.group(inputs, threshold: 0.3)
        for group in groups {
            for a in group.photos {
                for b in group.photos {
                    let va = inputs.first { $0.path == a.path }!.features.vector
                    let vb = inputs.first { $0.path == b.path }!.features.vector
                    #expect(SimilarPhotoGrouper.distance(va, vb) <= 0.3 * 1.25 + 1e-5)
                }
            }
        }
    }

    @Test func aestheticsWinsWhenEveryPhotoHasIt() {
        func photo(_ name: String, aesthetics: Double?, sharpness: Double, side: Int = 10, bytes: Int64 = 1) -> SimilarPhoto {
            SimilarPhoto(path: "/p/\(name)", allocatedSize: bytes, modified: nil, pixelWidth: side, pixelHeight: side,
                         sharpness: sharpness, aesthetics: aesthetics, captureDate: nil, distance: 0)
        }
        #expect(SimilarPhotoGrouper.bestIndex([photo("a", aesthetics: 0.2, sharpness: 900), photo("b", aesthetics: 0.6, sharpness: 10)]) == 1)
        #expect(SimilarPhotoGrouper.bestIndex([photo("a", aesthetics: nil, sharpness: 900), photo("b", aesthetics: 0.6, sharpness: 10)]) == 0)
        // A resized export never wins, even with a better score on the thumbnail.
        #expect(SimilarPhotoGrouper.bestIndex([photo("big", aesthetics: 0.5, sharpness: 10, side: 2400),
                                               photo("small", aesthetics: 0.9, sharpness: 99, side: 800)]) == 0)
        // Near-equal scores: the less compressed (bigger) file wins.
        #expect(SimilarPhotoGrouper.bestIndex([photo("q35", aesthetics: 0.55, sharpness: 1, bytes: 684_000),
                                               photo("orig", aesthetics: 0.53, sharpness: 1, bytes: 930_000)]) == 1)
    }

    @Test func removalNeverTakesAWholeGroup() {
        let groups = SimilarPhotoGrouper.group([
            input("a.jpg", vector(0), day: 1), input("b.jpg", vector(0, nudge: 0.05), day: 1),
        ], threshold: 0.4)
        let paths = Set(groups[0].photos.map(\.path))
        #expect(SimilarPhotoRemoval.items(groups: groups, selection: paths, home: home).items.isEmpty)
        let one = SimilarPhotoRemoval.items(groups: groups, selection: [groups[0].photos[1].path], home: home)
        #expect(one.items.count == 1)
        #expect(one.items[0].categoryID == "similar-photo")
    }

    @Test func photoKinds() {
        #expect(PhotoKinds.isPhoto("IMG_1.HEIC"))
        #expect(PhotoKinds.isPhoto("x.jpeg"))
        #expect(!PhotoKinds.isPhoto("movie.mov"))
        #expect(!PhotoKinds.isPhoto("jpg"))
    }
}

@Suite("Walker excluded names")
struct WalkerExcludedNamesTests {
    @Test func skipsDirectoriesByName() async throws {
        let fs = InMemoryFileSystem(home: "/Users/t")
        fs.addFile("/Users/t/Code/app/node_modules/x/big.bin", size: 5_000_000)
        fs.addFile("/Users/t/Code/app/src/big.bin", size: 5_000_000)
        var options = WalkOptions()
        options.excludedDirectoryNames = ["node_modules"]
        let summary = try await DiskWalker(reader: FileSystemDirectoryReader(fileSystem: fs), options: options).walk("/Users/t")
        #expect(summary.root.size == 5_000_000)
    }
}
