import Foundation
import Testing
@testable import CleanCoreKit

// Trash Bins: the per-user Trash on connected drives, next to ~/.Trash in System Junk.

@Suite("Trash on other drives")
struct TrashBinsTests {
    private let home = "/Users/alex"

    @Test func onlyRealDriveTrashFoldersBecomeARule() {
        #expect(JunkRules.volumeTrashRule(trashFolders: []) == nil)
        #expect(JunkRules.volumeTrashRule(trashFolders: ["/Volumes/Backup", "/Volumes/Backup/.Trashes", "/Volumes/../.Trashes/501",
                                                         "/Volumes/Backup/.Trashes/abc", "/tmp/.Trashes/501"]) == nil)
        let rule = JunkRules.volumeTrashRule(trashFolders: ["/Volumes/Backup/.Trashes/501/", "/Volumes/USB Stick/.Trashes/501"])
        #expect(rule?.paths == ["/Volumes/Backup/.Trashes/501/*", "/Volumes/USB Stick/.Trashes/501/*"])
        #expect(rule?.mode == .delete)
        #expect(rule?.risk == .review)
        #expect(rule?.displayGroup == "Trash Bins")
    }

    @Test func policyAllowsItemsInsideADriveTrashOnly() throws {
        let rules = JunkRules.withVolumeTrashes(try JunkRules.bundled(variables: FakeHome.junkVariables),
                                                trashFolders: ["/Volumes/Backup/.Trashes/501"])
        let policy = SafetyPolicy.forRules(rules, home: home)
        #expect(policy.check(URL(fileURLWithPath: "/Volumes/Backup/.Trashes/501/old.mov"), mode: .delete).isAllowed)
        for path in ["/Volumes/Backup/.Trashes/501", "/Volumes/Backup/.Trashes", "/Volumes/Backup/Movies/old.mov",
                     "/Volumes/Other/.Trashes/501/x", "/Volumes/Backup/.Trashes/502/x", "/Volumes/Backup/.Trashes/501/../../x"] {
            #expect(!policy.check(URL(fileURLWithPath: path), mode: .delete).isAllowed, "\(path) must be blocked")
        }
        // Without the drive rule, /Volumes stays fully blocked.
        let plain = SafetyPolicy.forRules(try JunkRules.bundled(variables: FakeHome.junkVariables), home: home)
        #expect(!plain.check(URL(fileURLWithPath: "/Volumes/Backup/.Trashes/501/old.mov"), mode: .delete).isAllowed)
    }

    @Test func scanGroupsBothTrashesAndNamesTheDrive() async throws {
        let fs = InMemoryFileSystem(home: home)
        fs.addDirectory("\(home)/.Trash")
        fs.addFile("\(home)/.Trash/old.dmg", size: 300_000_000)
        fs.addDirectory("/Volumes/Backup/.Trashes/501")
        fs.addFile("/Volumes/Backup/.Trashes/501/clip.mov", size: 900_000_000)
        let rules = JunkRules.withVolumeTrashes(try JunkRules.bundled(variables: FakeHome.junkVariables),
                                                trashFolders: ["/Volumes/Backup/.Trashes/501"])
        let result = try await JunkScanner(rules: rules, fileSystem: fs).scanToCompletion()
        let groups = JunkCatalog.group(result.items, rules: rules)
        let trash = try #require(groups.first { $0.id == "Trash Bins" })
        #expect(trash.items.count == 2)
        #expect(trash.items.allSatisfy { !$0.selectedByDefault })
        let drive = try #require(trash.items.first { $0.categoryID == JunkRules.volumeTrashRuleID })
        #expect(JunkCatalog.displayName(for: drive, rule: rules.first { $0.id == drive.categoryID }) == "clip.mov (on Backup)")
        // Already in the Trash: always deleted, whatever the Trash preference says.
        #expect(JunkRemovalPlan.effectiveMode(of: drive, preferTrash: true) == .delete)
    }

    @Test func mailDownloadsAreReviewOnlyAndSkippedWhileMailRuns() async throws {
        let fs = InMemoryFileSystem(home: home)
        let folder = "\(home)/Library/Containers/com.apple.mail/Data/Library/Mail Downloads"
        fs.addDirectory(folder)
        fs.addDirectory("\(folder)/5F1C")
        fs.addFile("\(folder)/5F1C/invoice.pdf", size: 2_000_000)
        let rules = try JunkRules.bundled(variables: FakeHome.junkVariables)
        let idle = try await JunkScanner(rules: rules, fileSystem: fs).scanToCompletion()
        let item = try #require(idle.items.first { $0.categoryID == "mail-downloads" })
        #expect(!item.selectedByDefault)
        #expect(item.mode == .trash)
        let busy = try await JunkScanner(rules: rules, fileSystem: fs)
            .scanToCompletion(options: ScanOptions(runningBundleIDs: ["com.apple.mail"]))
        #expect(!busy.items.contains { $0.categoryID == "mail-downloads" })
    }
}
