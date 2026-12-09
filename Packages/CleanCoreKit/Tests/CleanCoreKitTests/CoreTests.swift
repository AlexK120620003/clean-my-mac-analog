import Foundation
import Testing
@testable import CleanCoreKit

@Suite("Glob")
struct GlobTests {
    @Test func wildcardMatching() {
        #expect(Glob.matches("com.apple.Safari", pattern: "com.apple.*"))
        #expect(!Glob.matches("com.spotify.client", pattern: "com.apple.*"))
        #expect(Glob.matches("file.log", pattern: "*.log"))
        #expect(Glob.matches("a1", pattern: "a?"))
        #expect(!Glob.matches("abc", pattern: "a?"))
    }

    @Test func expandsAgainstFileSystem() {
        let fs = InMemoryFileSystem(home: "/Users/t")
        fs.addFile("/Users/t/Library/Caches/a/x", size: 10)
        fs.addFile("/Users/t/Library/Caches/b/y", size: 10)
        fs.addFile("/Users/t/Library/Caches/.hidden/z", size: 10)
        let result = Glob.expand("/Users/t/Library/Caches/*", in: fs)
        #expect(result.matches.map(\.lastPathComponent).sorted() == ["a", "b"])
    }

    @Test func reportsUnreadableDirectories() {
        let fs = InMemoryFileSystem(home: "/Users/t")
        fs.addDirectory("/Users/t/Library/Mail", readable: false)
        let result = Glob.expand("/Users/t/Library/Mail/*", in: fs)
        #expect(result.matches.isEmpty)
        #expect(result.inaccessible.map(\.path) == ["/Users/t/Library/Mail"])
    }
}

@Suite("SafetyPolicy")
struct SafetyPolicyTests {
    let home = "/Users/t"

    @Test func blocksSystemAndUserContent() {
        let policy = SafetyPolicy(home: home, allowedRoots: ["~/Library/Caches", "/System"])
        #expect(!policy.check(URL(fileURLWithPath: "/System/Library/Caches/x"), mode: .trash).isAllowed)
        #expect(!policy.check(URL(fileURLWithPath: "/usr/lib/x"), mode: .trash).isAllowed)
        #expect(!policy.check(URL(fileURLWithPath: "/Users/t/Documents/a.docx"), mode: .trash).isAllowed)
        #expect(policy.check(URL(fileURLWithPath: "/Users/t/Library/Caches/com.x"), mode: .delete).isAllowed)
    }

    @Test func neverAllowsTheRootItselfOrShallowRoots() {
        let policy = SafetyPolicy(home: home, allowedRoots: ["~/Library/Caches", "~", "~/Library", "/"])
        #expect(!policy.check(URL(fileURLWithPath: "/Users/t/Library/Caches"), mode: .trash).isAllowed)
        #expect(!policy.check(URL(fileURLWithPath: "/Users/t/Library/Preferences/x.plist"), mode: .trash).isAllowed)
        #expect(!policy.check(URL(fileURLWithPath: "/Users/t/anything"), mode: .trash).isAllowed)
        #expect(!policy.check(URL(fileURLWithPath: "/Users/t"), mode: .trash).isAllowed)
    }

    @Test func rejectsRelativeComponentsAndPhotosLibraries() {
        let policy = SafetyPolicy(home: home, allowedRoots: ["~/Library/Caches", "~/Pictures"], allowsUserContent: true)
        #expect(!policy.check(URL(fileURLWithPath: "/Users/t/Library/Caches/../Keychains/x"), mode: .trash).isAllowed)
        #expect(!policy.check(URL(fileURLWithPath: "/Users/t/Pictures/Photos Library.photoslibrary"), mode: .trash).isAllowed)
        #expect(!policy.check(URL(fileURLWithPath: "/Users/t/Pictures/Photos Library.photoslibrary/originals/a.heic"), mode: .trash).isAllowed)
    }

    @Test func userContentOnlyToTrashWhenOptedIn() {
        let policy = SafetyPolicy(home: home, allowedRoots: ["~/Movies"], allowsUserContent: true)
        let movie = URL(fileURLWithPath: "/Users/t/Movies/rec.mov")
        #expect(policy.check(movie, mode: .trash).isAllowed)
        #expect(!policy.check(movie, mode: .delete).isAllowed)
        #expect(!policy.check(URL(fileURLWithPath: "/Users/t/Movies"), mode: .trash).isAllowed)
    }

    @Test func userExclusionsWin() {
        let policy = SafetyPolicy(home: home, allowedRoots: ["~/Library/Caches"], userExclusions: ["~/Library/Caches/keep"])
        #expect(!policy.check(URL(fileURLWithPath: "/Users/t/Library/Caches/keep/x"), mode: .delete).isAllowed)
    }

    @Test func exactRulePathsAllowedOnlyAsTargets() {
        let rule = CleanupRule(id: "npm", title: "npm", paths: ["~/.npm/_cacache"], risk: .safe, mode: .delete, reason: "")
        let policy = SafetyPolicy.forRules([rule], home: home)
        #expect(policy.check(URL(fileURLWithPath: "/Users/t/.npm/_cacache"), mode: .delete).isAllowed)
        #expect(!policy.check(URL(fileURLWithPath: "/Users/t/.npm"), mode: .delete).isAllowed)
    }
}

@Suite("Rules and scanning")
struct ScanTests {
    @Test func bundledRulesDecode() throws {
        let set = try RuleLoader.bundled()
        #expect(set.rules.count >= 10)
        #expect(set.rules.contains { $0.id == "xcode-derived-data" })
    }

    @Test func duplicateRuleIDsAreRejected() {
        let json = #"{"version":1,"rules":[{"id":"a","module":"junk","title":"A","paths":["~/x/*"],"risk":"safe","mode":"trash","reason":"r"},{"id":"a","module":"junk","title":"A","paths":["~/y/*"],"risk":"safe","mode":"trash","reason":"r"}]}"#
        #expect(throws: RuleLoaderError.duplicateID("a")) { try RuleLoader.decode(Data(json.utf8)) }
    }

    @Test func scansFakeHome() async throws {
        let fs = FakeHome.make()
        let scanner = RuleScanner(rules: try RuleLoader.bundled().rules, fileSystem: fs)
        let result = try await scanner.scanToCompletion()
        let paths = result.items.map(\.url.path)
        #expect(paths.contains("/Users/alex/Library/Caches/com.spotify.client"))
        #expect(paths.contains("/Users/alex/Library/Developer/Xcode/DerivedData/CleanAnalog-gfhdkqzbx"))
        #expect(paths.contains("/Users/alex/.npm/_cacache"))
        // Excluded by rule and never user content.
        #expect(!paths.contains("/Users/alex/Library/Caches/com.apple.Safari"))
        #expect(!paths.contains { $0.contains("/Documents/") || $0.contains("/Movies/") })
        // Review items are not pre-selected.
        let backup = try #require(result.items.first { $0.categoryID == "ios-backups" })
        #expect(backup.risk == .review)
        #expect(!backup.selectedByDefault)
    }

    @Test func skipsRulesForRunningApps() async throws {
        let fs = FakeHome.make()
        let scanner = RuleScanner(rules: try RuleLoader.bundled().rules, fileSystem: fs)
        let result = try await scanner.scanToCompletion(options: ScanOptions(runningBundleIDs: ["com.apple.dt.Xcode"]))
        #expect(!result.items.contains { $0.categoryID == "xcode-derived-data" })
    }
}

@Suite("SafeRemover")
struct RemoverTests {
    func scanned() async throws -> (InMemoryFileSystem, [ScanItem], SafetyPolicy) {
        let fs = FakeHome.make()
        let rules = try RuleLoader.bundled().rules
        let result = try await RuleScanner(rules: rules, fileSystem: fs).scanToCompletion()
        return (fs, result.items, SafetyPolicy.forRules(rules, home: fs.homeDirectory.path))
    }

    @Test func dryRunTouchesNothingButLogs() async throws {
        let (fs, items, policy) = try await scanned()
        let log = InMemoryOperationLog()
        let remover = SafeRemover(fileSystem: fs, operations: fs, policy: policy, log: log)
        let safe = items.filter(\.selectedByDefault)
        let report = await remover.remove(RemoveRequest(items: safe, dryRun: true))
        #expect(report.dryRun)
        #expect(report.succeeded.count == safe.count)
        #expect(report.freedBytesMeasured == nil)
        #expect(fs.trashed.isEmpty && fs.deleted.isEmpty)
        #expect(safe.allSatisfy { fs.exists($0.url) })
        #expect(try log.readAll().count == 1)
    }

    @Test func trashesAndDeletesAccordingToMode() async throws {
        let (fs, items, policy) = try await scanned()
        let remover = SafeRemover(fileSystem: fs, operations: fs, policy: policy, log: nil)
        let derived = items.filter { $0.categoryID == "xcode-derived-data" }
        let report = await remover.remove(RemoveRequest(items: derived, modeOverride: nil, dryRun: false))
        #expect(report.failed.isEmpty)
        #expect(fs.deleted.count == derived.count)
        #expect((report.freedBytesMeasured ?? 0) == report.freedBytesEstimated)
        #expect(report.mode == .delete)
    }

    @Test func trashMoveIsNotMeasuredAndCountsTheEstimate() async throws {
        let (fs, items, policy) = try await scanned()
        let log = InMemoryOperationLog()
        let remover = SafeRemover(fileSystem: fs, operations: fs, policy: policy, log: log)
        let safe = items.filter(\.selectedByDefault)
        let report = await remover.remove(RemoveRequest(items: safe, modeOverride: .trash, dryRun: false))
        #expect(report.mode == .trash)
        #expect(report.freedBytesMeasured == nil)
        #expect(report.freedBytes == report.freedBytesEstimated && report.freedBytes > 0)
        let record = try #require(try log.readAll().first)
        #expect(OperationHistory.freedBytes(record) == report.freedBytesEstimated)
    }

    @Test func refusesItemsOutsidePolicy() async throws {
        let fs = FakeHome.make()
        let policy = SafetyPolicy(home: fs.homeDirectory.path, allowedRoots: ["~/Library/Caches"])
        let remover = SafeRemover(fileSystem: fs, operations: fs, policy: policy, log: nil)
        let evil = ScanItem(url: URL(fileURLWithPath: "/Users/alex/Documents/Diploma_draft_final_v7.docx"), sizeBytes: 1,
                            isDirectory: false, moduleID: .junk, categoryID: "x", risk: .safe, reason: "")
        let report = await remover.remove(RemoveRequest(items: [evil], dryRun: false))
        #expect(report.succeeded.isEmpty)
        #expect(report.failed.count == 1)
        #expect(fs.exists(evil.url))
    }

    @Test func adminItemsAreSkipped() async throws {
        let fs = FakeHome.make()
        let item = ScanItem(url: URL(fileURLWithPath: "/Library/Caches/x"), sizeBytes: 1, isDirectory: true,
                            moduleID: .junk, categoryID: "system-caches", risk: .review, reason: "", requiresAdmin: true)
        let remover = SafeRemover(fileSystem: fs, operations: fs, policy: SafetyPolicy(home: "/Users/alex", allowedRoots: ["/Library/Caches"]), log: nil)
        let report = await remover.remove(RemoveRequest(items: [item], dryRun: false))
        #expect(report.skippedNeedsAdmin == [item.id])
    }

    @Test func keepsReviewedFilesThatChangedAfterTheScan() async throws {
        let fs = InMemoryFileSystem(home: "/Users/alex")
        let scan = Date().addingTimeInterval(-600)
        let root = "/Users/alex/Library/Caches/demo"
        fs.addFile("\(root)/old.bin", size: 10, modified: scan.addingTimeInterval(-3_600))
        fs.addFile("\(root)/edited.bin", size: 10, modified: scan.addingTimeInterval(60))
        fs.addFile("\(root)/live.log", size: 10, modified: scan.addingTimeInterval(60))
        fs.addFile("\(root)/future.bin", size: 10, modified: Date().addingTimeInterval(86_400))
        // The folder itself is new (created now), and so is the file inside it.
        fs.addFile("\(root)/folder/inner.bin", size: 10, modified: scan.addingTimeInterval(60))

        func item(_ name: String, risk: Risk = .review, isDirectory: Bool = false) -> ScanItem {
            ScanItem(url: URL(fileURLWithPath: "\(root)/\(name)"), sizeBytes: 10, isDirectory: isDirectory,
                     moduleID: .junk, categoryID: "x", risk: risk, reason: "")
        }
        let old = item("old.bin"), edited = item("edited.bin"), future = item("future.bin")
        // Pre-selected by the scan: disposable, so a change does not matter.
        let live = item("live.log", risk: .safe)
        let folder = item("folder", isDirectory: true)
        let all = [old, edited, live, future, folder]

        let policy = SafetyPolicy(home: "/Users/alex", allowedRoots: ["~/Library/Caches"])
        let remover = SafeRemover(fileSystem: fs, operations: fs, policy: policy, log: nil)

        // A dry run reports the same thing and touches nothing.
        let rehearsal = await remover.remove(RemoveRequest(items: all, dryRun: true, unchangedSince: scan))
        #expect(rehearsal.changedSinceScan.map(\.itemID) == [edited.id])
        #expect(fs.trashed.isEmpty)

        let report = await remover.remove(RemoveRequest(items: all, dryRun: false, unchangedSince: scan))
        #expect(report.succeeded == [old.id, live.id, future.id, folder.id])
        #expect(report.failed.map(\.itemID) == [edited.id])
        #expect(report.failed.first?.message == RemoveFailure.changedSinceScanMessage)
        #expect(report.problemsNote == ", 1 changed since the scan and was kept")
        #expect(fs.exists(edited.url))

        // Without a scan time the check is off.
        let unchecked = await remover.remove(RemoveRequest(items: [edited], dryRun: false))
        #expect(unchecked.succeeded == [edited.id])
        #expect(unchecked.problemsNote.isEmpty)
    }

    @Test func problemsNoteSeparatesChangedFromFailed() {
        func report(_ failed: [RemoveFailure]) -> RemoveReport {
            RemoveReport(freedBytesEstimated: 0, freedBytesMeasured: nil, succeeded: [], failed: failed,
                         skippedNeedsAdmin: [], dryRun: false, mode: .trash)
        }
        let changed = { (id: String) in RemoveFailure(itemID: id, path: "/\(id)", message: RemoveFailure.changedSinceScanMessage) }
        let broken = RemoveFailure(itemID: "c", path: "/c", message: "Permission denied")
        #expect(report([]).problemsNote.isEmpty)
        #expect(report([broken]).problemsNote == ", 1 failed")
        #expect(report([changed("a"), changed("b"), broken]).problemsNote == ", 2 changed since the scan and were kept, 1 failed")
    }
}

@Suite("Formatting and log")
struct MiscTests {
    @Test func bytes() {
        #expect(ByteFormat.string(9_600_000_000) == "9.6 GB")
        #expect(ByteFormat.string(103_000_000_000) == "103 GB")
        #expect(ByteFormat.string(860_000_000) == "860 MB")
        #expect(ByteFormat.about(12_400_000_000) == "about 12.4 GB")
        #expect(CountFormat.items(1284) == "1,284 items")
        #expect(CountFormat.items(1) == "1 item")
    }

    @Test func pathFormatting() {
        #expect(PathFormat.abbreviated("/Users/a/Library", home: "/Users/a") == "~/Library")
        #expect(PathFormat.middleTruncated("abcdefghijklmnopqrstuvwxyz", max: 11).count == 11)
    }

    @Test func idsAreStable() {
        #expect(ScanItem.makeID(path: "/a", module: .junk) == ScanItem.makeID(path: "/a", module: .junk))
        #expect(ScanItem.makeID(path: "/a", module: .junk) != ScanItem.makeID(path: "/a", module: .largeFiles))
    }

    @Test func jsonlLogRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let log = JSONLOperationLog(fileURL: dir.appendingPathComponent("ops.jsonl"))
        let record = OperationRecord(date: Date(timeIntervalSince1970: 1_800_000_000), module: .junk, mode: .trash, dryRun: true,
                                     succeededCount: 2, failedCount: 0, skippedCount: 0, bytesEstimated: 10,
                                     bytesMeasured: nil, paths: ["/a", "/b"], failures: [])
        try log.append(record)
        try log.append(record)
        let all = try log.readAll()
        #expect(all.count == 2)
        #expect(all.first?.paths == ["/a", "/b"])
        try? FileManager.default.removeItem(at: dir)
    }
}

@Suite("Undo")
struct UndoTests {
    @Test func trashedItemsCanBeRestored() async throws {
        let fs = FakeHome.make()
        let rules = try RuleLoader.bundled().rules
        let items = try await RuleScanner(rules: rules, fileSystem: fs).scanToCompletion().items.filter { $0.categoryID == "user-caches" }
        let remover = SafeRemover(fileSystem: fs, operations: fs, policy: .forRules(rules, home: fs.homeDirectory.path), log: nil)
        let report = await remover.remove(RemoveRequest(items: items, modeOverride: .trash, dryRun: false))
        #expect(report.canUndo)
        #expect(items.allSatisfy { !fs.exists($0.url) })
        let failed = remover.restore(report.trashed)
        #expect(failed.isEmpty)
        #expect(items.allSatisfy { fs.exists($0.url) })
    }
}

@Suite("Rule overlap")
struct OverlapTests {
    @Test func pathMatchedByTwoRulesIsReportedOnce() async throws {
        let fs = FakeHome.make()
        let result = try await RuleScanner(rules: try RuleLoader.bundled().rules, fileSystem: fs).scanToCompletion()
        let paths = result.items.map(\.url.path)
        #expect(paths.count == Set(paths).count)
        #expect(result.items.first { $0.url.path.hasSuffix("Caches/Homebrew/downloads") }?.categoryID == "homebrew-cache")
    }
}
