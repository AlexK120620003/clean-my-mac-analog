import Foundation
import Testing
@testable import CleanCoreKit

// WP9: leftovers of removed apps.

private func demoHome(now: Date) -> InMemoryFileSystem {
    let fake = FakeHome.make(now: now)
    AppDemo.install(into: fake, now: now)
    OrphanDemo.install(into: fake, now: now)
    return fake
}

private func demoApps(_ fake: InMemoryFileSystem, now: Date) async -> [InstalledApp] {
    await AppScanner(fileSystem: fake, reader: AppDemo.reader(home: fake.homeDirectory.path, now: now), homebrew: DemoHomebrew()).installedApps()
}

@Suite("OrphanFinder")
struct OrphanFinderTests {
    @Test func demoGroups() async {
        let now = Date()
        let fake = demoHome(now: now)
        let home = fake.homeDirectory.path
        let finder = OrphanFinder(fileSystem: fake, readData: OrphanDemo.readData(home: home), now: now)
        let result = finder.find(installedApps: await demoApps(fake, now: now))
        let byName = Dictionary(result.groups.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })

        let zoom = byName["Zoom"]
        #expect(zoom?.confidence == .high)
        #expect(Set(zoom?.items.map { PathFormat.abbreviated($0.url.path, home: home) } ?? []) == [
            "~/Library/Application Support/zoom.us", "~/Library/Caches/us.zoom.xos", "~/Library/Preferences/us.zoom.xos.plist",
        ])
        let discord = byName["Discord"]
        #expect(discord?.confidence == .high)
        #expect(discord?.items.count == 4)
        #expect(discord?.items.first { $0.url.lastPathComponent == "discord" }?.risk == .caution) // plain name stays caution
        #expect(discord?.items.first { $0.url.lastPathComponent == "com.hnc.Discord" }?.risk == .review)
        // FakeHome's Spotify cache was written yesterday: something may still use it.
        #expect(byName["Spotify"]?.confidence == .low)
        #expect(byName["Sketch"]?.confidence == .low)
        #expect(byName["Example"]?.reason == "A launch agent whose program is gone")

        // Nothing pre-selected, everything in the user's Library, removal goes to the Trash.
        let items = result.groups.flatMap(\.items)
        #expect(items.allSatisfy { !$0.selectedByDefault && $0.mode == .trash && !$0.requiresAdmin && $0.moduleID == .leftovers })
        // Data of installed apps, Apple's data, a working Homebrew service and the shared Google folder are not leftovers.
        let paths = items.map(\.url.path)
        #expect(!paths.contains { $0.contains("VSCode") || $0.contains("docker") || $0.contains("Figma") || $0.contains("com.apple.") })
        #expect(!paths.contains { $0.contains("homebrew.mxcl") || $0.hasSuffix("/Google") })
        // Every item passes the removal policy.
        let policy = finder.removalPolicy()
        #expect(items.allSatisfy { policy.check($0.url, mode: .trash).isAllowed })
    }

    @Test func recentlyChangedIsLowConfidence() async {
        let now = Date()
        let fake = FakeHome.make(now: now)
        fake.addFile("/Users/alex/Library/Containers/com.old.thing/Data/x", size: 1_000, modified: now.addingTimeInterval(-2 * 86_400))
        let finder = OrphanFinder(fileSystem: fake, now: now)
        let group = finder.find(installedApps: []).groups.first { $0.bundleIDs == ["com.old.thing"] }
        #expect(group?.confidence == .low)
        #expect(group?.reason.hasPrefix("Changed in the last 7 days") == true)
    }

    @Test func containersAreEvidenceWhenOld() async {
        let now = Date()
        let fake = FakeHome.make(now: now)
        fake.addFile("/Users/alex/Library/Containers/com.old.thing/Data/x", size: 1_000, modified: now.addingTimeInterval(-90 * 86_400))
        let group = OrphanFinder(fileSystem: fake, now: now).find(installedApps: []).groups.first { $0.bundleIDs == ["com.old.thing"] }
        #expect(group?.confidence == .high)
        #expect(group?.name == "Thing")
    }

    @Test func installedElsewhereIsSkipped() async {
        let now = Date()
        let fake = FakeHome.make(now: now)
        let old = now.addingTimeInterval(-90 * 86_400)
        fake.addFile("/Users/alex/Library/Caches/com.vendor.tool/cache", size: 1_000, modified: old)
        fake.addFile("/Users/alex/Library/Preferences/com.vendor.tool.helper.plist", size: 1_000, modified: old)
        let finder = OrphanFinder(fileSystem: fake, locator: DemoBundleLocator(installed: ["com.vendor.Tool"]), now: now)
        #expect(!finder.find(installedApps: []).groups.contains { $0.id == "com.vendor" })
        // Without the locator the same data is reported.
        #expect(OrphanFinder(fileSystem: fake, now: now).find(installedApps: []).groups.contains { $0.id == "com.vendor" })
    }

    @Test func plainFolderNamedAfterInstalledAppIsNeverOffered() async {
        let now = Date()
        let fake = FakeHome.make(now: now)
        let old = now.addingTimeInterval(-90 * 86_400)
        // Google Drive was removed, Chrome is installed: "Google" holds Chrome's profile.
        fake.addFile("/Users/alex/Library/Application Support/Google/Chrome/Default/History", size: 1_000, modified: old)
        fake.addFile("/Users/alex/Library/Caches/com.google.drivefs/x", size: 1_000, modified: old)
        fake.addFile("/Users/alex/Library/Preferences/com.google.drivefs.plist", size: 1_000, modified: old)
        let chrome = InstalledApp(url: URL(fileURLWithPath: "/Applications/Google Chrome.app"), bundleID: "com.google.Chrome",
                                  name: "Google Chrome", source: .direct)
        let docs = InstalledApp(url: URL(fileURLWithPath: "/Applications/Google Docs.app"), bundleID: "com.google.Docs",
                                name: "Google Docs", source: .direct)
        let groups = OrphanFinder(fileSystem: fake, now: now).find(installedApps: [chrome, docs]).groups
        let paths = groups.flatMap(\.items).map(\.url.lastPathComponent)
        #expect(!paths.contains("Google"))
        // "google" is a word of the installed apps' names, so Drive's data is not offered either.
        #expect(!groups.contains { $0.id == "com.google" })
    }

    @Test func sameVendorAsInstalledAppIsLowConfidence() async {
        let now = Date()
        let fake = FakeHome.make(now: now)
        let old = now.addingTimeInterval(-90 * 86_400)
        fake.addFile("/Users/alex/Library/Containers/com.acme.reports/Data/x", size: 1_000, modified: old)
        let a = InstalledApp(url: URL(fileURLWithPath: "/Applications/Writer.app"), bundleID: "com.acme.writer", name: "Writer", source: .direct)
        let b = InstalledApp(url: URL(fileURLWithPath: "/Applications/Sheets.app"), bundleID: "com.acme.sheets", name: "Sheets", source: .direct)
        let group = OrphanFinder(fileSystem: fake, now: now).find(installedApps: [a, b]).groups.first { $0.id == "com.acme" }
        #expect(group?.confidence == .low)
        #expect(group?.reason.hasPrefix("Same developer as") == true)
    }

    @Test func helperNamedAfterInstalledAppIsDropped() async {
        let now = Date()
        let fake = FakeHome.make(now: now)
        let old = now.addingTimeInterval(-90 * 86_400)
        fake.addFile("/Users/alex/Library/Caches/com.discord.discord.ShipIt/x", size: 1_000, modified: old)
        fake.addFile("/Users/alex/Library/Preferences/com.discord.discord.ShipIt.plist", size: 1_000, modified: old)
        let discord = InstalledApp(url: URL(fileURLWithPath: "/Applications/Discord.app"), bundleID: "com.hnc.Discord",
                                   name: "Discord", source: .direct)
        let finder = OrphanFinder(fileSystem: fake, now: now)
        #expect(!finder.find(installedApps: [discord]).groups.contains { $0.id == "com.discord" })
        #expect(finder.find(installedApps: []).groups.contains { $0.id == "com.discord" })
    }

    @Test func bundleIDShapes() {
        #expect(OrphanFinder.bundleID(fromName: "us.zoom.xos.plist") == "us.zoom.xos")
        #expect(OrphanFinder.bundleID(fromName: "group.com.x.app") == "com.x.app")
        #expect(OrphanFinder.bundleID(fromName: "ABCDE12345.com.x.app") == "com.x.app")
        #expect(OrphanFinder.bundleID(fromName: "com.x.app.3F2A1B7C-0000-4E21-9A61-6A8E1D0F55AA.plist") == "com.x.app")
        #expect(OrphanFinder.bundleID(fromName: "com.x.App.savedState") == "com.x.App")
        #expect(OrphanFinder.bundleID(fromName: "zoom.us") == nil)
        #expect(OrphanFinder.bundleID(fromName: "Docker Desktop") == nil)
        #expect(OrphanFinder.bundleID(fromName: "homebrew.mxcl.postgresql") == nil)
        #expect(OrphanFinder.bundleID(fromName: "2.0.1") == nil)
    }

    @Test func appleAndSystemNamesAreIgnored() {
        #expect(OrphanFinder.isIgnored("com.apple.finder"))
        #expect(OrphanFinder.isIgnored("group.com.apple.notes"))
        #expect(OrphanFinder.isIgnored("abcde12345.com.apple.mail"))
        #expect(OrphanFinder.isIgnored("is.workflow.my.app"))
        #expect(!OrphanFinder.isIgnored("us.zoom.xos"))
    }

    @Test func nameGuesses() {
        #expect(OrphanFinder.guessName(key: "us.zoom", ids: ["us.zoom.xos"]) == "Zoom")
        #expect(OrphanFinder.guessName(key: "com.bohemiancoding", ids: ["com.bohemiancoding.sketch3"]) == "Sketch")
        #expect(OrphanFinder.guessName(key: "com.spotify", ids: ["com.spotify.client"]) == "Spotify")
        // The folder's own spelling gives the capitals back.
        #expect(OrphanFinder.guessName(key: "com.github", ids: ["com.github.githubclient"],
                                       fileNames: ["com.github.GitHubClient", "com.github.GitHubClient.plist"]) == "GitHubClient")
        #expect(OrphanFinder.guessName(key: "com.github", ids: ["com.github.githubclient"]) == "Githubclient")
        #expect(OrphanFinder.displayWord("PasteNow") == "PasteNow" && OrphanFinder.displayWord("iTerm") == "iTerm")
        #expect(OrphanFinder.guessName(key: "com.vendor", ids: ["com.vendor.one", "com.vendor.two"]) == "Vendor")
        #expect(OrphanFinder.guessName(key: "com.aiv", ids: ["com.aiv.x"]) == "com.aiv.x")
        #expect(OrphanFinder.guessName(key: "com.microsoft", ids: ["com.microsoft.storage"]) == "com.microsoft.storage")
    }
}
