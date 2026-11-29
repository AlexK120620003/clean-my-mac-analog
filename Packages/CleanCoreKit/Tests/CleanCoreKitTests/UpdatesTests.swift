import Foundation
import Testing
@testable import CleanCoreKit

// WP9: version comparison, appcast / brew / mas / App Store parsing, the update checker.

private func app(_ bundleID: String, _ name: String, version: String?, source: AppSource = .direct, cask: String? = nil) -> InstalledApp {
    InstalledApp(url: URL(fileURLWithPath: "/Applications/\(name).app"), bundleID: bundleID, name: name, version: version,
                 source: source,
                 homebrewCask: cask.map { HomebrewCask(token: $0, installedVersion: version, appNames: ["\(name).app"], zapPaths: []) })
}

@Suite("VersionComparator")
struct VersionComparatorTests {
    @Test func numericComponents() {
        #expect(VersionComparator.compare("1.10", "1.9") > 0)
        #expect(VersionComparator.compare("1.2.3", "1.2.4") < 0)
        #expect(VersionComparator.compare("126.2", "125.10") > 0)
        #expect(VersionComparator.compare("10", "9") > 0)
    }

    @Test func trailingZerosAreEqual() {
        #expect(VersionComparator.compare("4.50", "4.50.0") == 0)
        #expect(VersionComparator.compare("1.0.0", "1") == 0)
        #expect(!VersionComparator.isNewer("4.50.0", than: "4.50"))
    }

    @Test func prereleasesAreOlder() {
        #expect(VersionComparator.compare("1.0b1", "1.0") < 0)
        #expect(VersionComparator.compare("1.0", "1.0b1") > 0)
        #expect(VersionComparator.compare("1.0.1", "1.0b1") > 0)
        #expect(VersionComparator.compare("2.0b2", "2.0b1") > 0)
        #expect(VersionComparator.compare("2.0rc1", "2.0b9") > 0)
    }

    @Test func leadingVAndBuildNumbers() {
        #expect(VersionComparator.compare("v1.2", "1.2") == 0)
        #expect(VersionComparator.compare("12346", "12345") > 0)
        #expect(VersionComparator.compare("1.2 (100)", "1.2 (99)") > 0)
    }

    @Test func caskVersions() {
        #expect(VersionComparator.caskDisplayVersion("4.50.0,209931") == "4.50.0")
        #expect(VersionComparator.caskDisplayVersion("latest") == nil)
        #expect(VersionComparator.caskDisplayVersion("1.107.1") == "1.107.1")
    }
}

@Suite("AppcastParser")
struct AppcastParserTests {
    @Test func parsesBothSparkleStyles() {
        let items = AppcastParser.parse(Data(UpdatesDemo.figmaAppcast.utf8))
        #expect(items.count == 3)
        #expect(items[0].channel == "beta")
        #expect(items[1].version == "126.2.0")
        #expect(items[1].shortVersion == "126.2")
        #expect(items[1].minimumSystemVersion == "13.0")
        #expect(items[1].releaseNotesURL?.absoluteString == "https://updates.example.com/figma/126.2.html")
        #expect(items[1].notes == "What's new Variables in prototypes Performance improvements")
    }

    @Test func bestItemSkipsBetaAndTooNewSystems() {
        let items = [
            AppcastItem(version: "300", shortVersion: "3.0", minimumSystemVersion: "28.0"),
            AppcastItem(version: "250", shortVersion: "2.5", channel: "beta"),
            AppcastItem(version: "220", shortVersion: "2.2", os: "windows"),
            AppcastItem(version: "210", shortVersion: "2.1"),
            AppcastItem(version: "200", shortVersion: "2.0"),
        ]
        #expect(AppcastParser.bestItem(in: items, osVersion: "27.2")?.shortVersion == "2.1")
        #expect(AppcastParser.bestItem(in: items, osVersion: "28.1")?.shortVersion == "3.0")
    }

    @Test func elementStyleAndOtherPrefix() {
        let xml = """
        <rss xmlns:s="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item>
        <title>App 2.0</title><s:version>2000</s:version><s:shortVersionString>2.0</s:shortVersionString>
        <enclosure url="https://x.example/a.dmg" s:os="macos"/></item></channel></rss>
        """
        let items = AppcastParser.parse(Data(xml.utf8))
        #expect(items == [AppcastItem(version: "2000", shortVersion: "2.0", title: "App 2.0", os: "macos")])
    }

    @Test func brokenFeedsDoNotCrash() {
        #expect(AppcastParser.parse(Data("not xml at all".utf8)).isEmpty)
        #expect(AppcastParser.parse(Data("<rss><channel><item><title>x".utf8)).isEmpty)
    }

    @Test func htmlToPlainText() {
        #expect(AppcastParser.plainText(fromHTML: "<p>Fixes &amp; <b>speed</b></p><style>p{color:red}</style>") == "Fixes & speed")
        let long = String(repeating: "word ", count: 100)
        let cut = AppcastParser.plainText(fromHTML: long, limit: 20)
        #expect(cut == "word word word word…")
        #expect(AppcastParser.plainText(fromHTML: "  <br/> ") == nil)
    }

    @Test func onlyWebLinks() {
        #expect(AppcastParser.webURL("javascript:alert(1)") == nil)
        #expect(AppcastParser.webURL("file:///etc/passwd") == nil)
        #expect(AppcastParser.webURL(" https://example.com/notes ") != nil)
    }
}

@Suite("Update parsers")
struct UpdateParserTests {
    @Test func brewOutdated() throws {
        let casks = try HomebrewOutdatedParser.parse("Warning: something\n" + UpdatesDemo.brewOutdated + "\n")
        #expect(casks == [HomebrewOutdatedCask(token: "visual-studio-code", installedVersions: ["1.106.0"], currentVersion: "1.107.1")])
        let old = try HomebrewOutdatedParser.parse(Data(#"{"casks":[{"name":"docker","installed_versions":"4.50.0","current_version":"4.52.0,1"}]}"#.utf8))
        #expect(old.first?.installedVersions == ["4.50.0"])
        #expect(throws: HomebrewOutdatedParser.ParseError.noJSON) { try HomebrewOutdatedParser.parse("Error: no brew") }
    }

    @Test func brewRejectsBadTokens() throws {
        let casks = try HomebrewOutdatedParser.parse(Data(#"{"casks":[{"name":"--force","installed_versions":["1"],"current_version":"2"}]}"#.utf8))
        #expect(casks.isEmpty)
    }

    @Test func masOutdated() {
        let output = """
        497799835 Xcode (15.0 -> 15.1)
           1480068668  Messenger  (1.2.3 -> 1.3)
        garbage line
        """
        let apps = MasOutdatedParser.parse(output)
        #expect(apps == [
            MasOutdatedApp(appID: 497_799_835, name: "Xcode", installedVersion: "15.0", availableVersion: "15.1"),
            MasOutdatedApp(appID: 1_480_068_668, name: "Messenger", installedVersion: "1.2.3", availableVersion: "1.3"),
        ])
    }

    @Test func appStoreLookup() {
        let results = AppStoreLookup.parse(Data(UpdatesDemo.telegramLookup.utf8))
        #expect(results.first?.version == "12.2")
        #expect(results.first?.trackID == 747_648_890)
        #expect(results.first?.minimumOSVersion == "10.13")
        let url = AppStoreLookup.url(bundleID: "ru.keepcoder.Telegram", country: "IE")
        #expect(url?.absoluteString == "https://itunes.apple.com/lookup?bundleId=ru.keepcoder.Telegram&entity=macSoftware&country=ie")
        #expect(AppStoreLookup.url(bundleID: "x", country: "../")?.query?.contains("country") == false)
    }

    @Test func systemUpdateStatus() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let status = SystemUpdateStatus.parse(preferences: [
            "LastSuccessfulDate": date,
            "RecommendedUpdates": [["Display Name": "macOS Tahoe", "Display Version": "27.3"], ["Identifier": "XProtect"]],
        ], currentVersion: "27.2")
        #expect(status.pending == ["macOS Tahoe 27.3", "XProtect"])
        #expect(status.lastCheck == date)
    }
}

@Suite("UpdateChecker")
struct UpdateCheckerTests {
    @Test func demoFindsAllThreeSources() async {
        let fake = FakeHome.make()
        AppDemo.install(into: fake)
        let apps = await AppScanner(fileSystem: fake, reader: AppDemo.reader(home: fake.homeDirectory.path), homebrew: DemoHomebrew()).installedApps()
        let summary = await UpdatesDemo.checker().checkToCompletion(apps: apps)
        let found = Dictionary(uniqueKeysWithValues: summary.updates.map { ($0.app.name, $0) })
        #expect(found.count == 3)
        #expect(found["Visual Studio Code"]?.source == .homebrew)
        #expect(found["Visual Studio Code"]?.availableVersion == "1.107.1")
        #expect(found["Visual Studio Code"]?.caskToken == "visual-studio-code")
        #expect(found["Figma"]?.source == .sparkle)
        #expect(found["Figma"]?.availableVersion == "126.2")
        #expect(found["Figma"]?.releaseNotesURL != nil)
        #expect(found["Telegram"]?.source == .appStore)
        #expect(found["Telegram"]?.appStoreID == 747_648_890)
        #expect(summary.problems.isEmpty)
        #expect(found["Safari"] == nil)
    }

    @Test func homebrewRecordStaleAfterSelfUpdate() {
        let code = app("com.microsoft.VSCode", "Visual Studio Code", version: "1.107.1", source: .homebrew, cask: "visual-studio-code")
        let casks = [HomebrewOutdatedCask(token: "visual-studio-code", installedVersions: ["1.106.0"], currentVersion: "1.107.1")]
        #expect(UpdateChecker.homebrewUpdates(casks, apps: [code]).isEmpty)
        let older = app("com.microsoft.VSCode", "Visual Studio Code", version: "1.105.0", source: .homebrew, cask: "visual-studio-code")
        #expect(UpdateChecker.homebrewUpdates(casks, apps: [older]).first?.installedVersion == "1.105.0")
    }

    @Test func sparkleComparesBuilds() {
        let a = app("com.x.app", "X", version: "2.1")
        let info = SparkleAppInfo(feedURL: URL(string: "https://x.example/a.xml")!, bundleVersion: "2100", shortVersion: "2.1")
        // Same marketing version, newer build: an update, shown with builds.
        let rebuild = UpdateChecker.sparkleUpdate(app: a, info: info, item: AppcastItem(version: "2101", shortVersion: "2.1"))
        #expect(rebuild?.installedVersion == "2.1 (2100)")
        #expect(rebuild?.availableVersion == "2.1 (2101)")
        // Older or equal builds are not updates.
        #expect(UpdateChecker.sparkleUpdate(app: a, info: info, item: AppcastItem(version: "2100", shortVersion: "2.1")) == nil)
        #expect(UpdateChecker.sparkleUpdate(app: a, info: info, item: AppcastItem(version: "2000", shortVersion: "2.0")) == nil)
        // A higher build with a lower marketing version (renumbered feed) is skipped.
        #expect(UpdateChecker.sparkleUpdate(app: a, info: info, item: AppcastItem(version: "9999", shortVersion: "1.9")) == nil)
        // No build in the feed: short versions.
        #expect(UpdateChecker.sparkleUpdate(app: a, info: info, item: AppcastItem(shortVersion: "2.2"))?.availableVersion == "2.2")
    }

    @Test func unreachableFeedsBecomeOneProblem() async {
        struct Reader: SparkleInfoReading {
            func sparkleInfo(for app: InstalledApp) -> SparkleAppInfo? {
                SparkleAppInfo(feedURL: URL(string: "https://down.example/\(app.bundleID).xml")!, bundleVersion: "1", shortVersion: "1.0")
            }
        }
        let apps = (1...5).map { app("com.x.app\($0)", "App \($0)", version: "1.0") }
        let checker = UpdateChecker(sparkle: Reader(), fetcher: DemoFeedFetcher(responses: [:]), homebrew: nil, mas: nil, osVersion: "27.2")
        let summary = await checker.checkToCompletion(apps: apps)
        #expect(summary.updates.isEmpty)
        #expect(summary.problems.count == 1)
        #expect(summary.problems.first?.message == "Could not read the update feed of App 1, App 2, App 3 and 2 more.")
        #expect(summary.checkedCounts[.sparkle] == 5)
    }

    @Test func masWinsOverLookupAndMatchesByName() async {
        let telegram = app("ru.keepcoder.Telegram", "Telegram", version: "12.1", source: .appStore)
        let checker = UpdateChecker(sparkle: DemoSparkleReader(), fetcher: DemoFeedFetcher(responses: [:]), homebrew: nil,
                                    mas: DemoMas(output: "747648890 Telegram (12.1 -> 12.3)\n1 Unknown App (1 -> 2)"), osVersion: "27.2")
        #expect(checker.jobs(for: [telegram]).count == 1)
        let summary = await checker.checkToCompletion(apps: [telegram])
        #expect(summary.updates.map(\.availableVersion) == ["12.3"])
        #expect(summary.updates.first?.appStoreID == 747_648_890)
    }

    @Test func homebrewBeatsSparkleForTheSameApp() {
        let a = app("com.x.app", "X", version: "1.0", source: .homebrew, cask: "x")
        let sparkle = AppUpdate(app: a, installedVersion: "1.0", availableVersion: "1.2", source: .sparkle)
        let brew = AppUpdate(app: a, installedVersion: "1.0", availableVersion: "1.1", source: .homebrew, caskToken: "x")
        #expect(UpdateChecker.prefer(brew, over: sparkle))
        #expect(!UpdateChecker.prefer(sparkle, over: brew))
    }

    @Test func caskAppsDoNotShowAsSparkleWhileHomebrewIsPending() async {
        let figma = app("com.figma.Desktop", "Figma", version: "125.10", source: .homebrew, cask: "figma")
        let brew = DemoHomebrewUpdates(outdatedOutput: """
        {"formulae": [], "casks": [{"name": "figma", "installed_versions": ["125.10"], "current_version": "999.0"}]}
        """)
        let checker = UpdateChecker(sparkle: DemoSparkleReader(), fetcher: DemoFeedFetcher(), homebrew: brew, mas: nil, osVersion: "27.2")
        var found: [UpdateSource] = []
        for await event in checker.check(apps: [figma]) {
            if case let .found(update) = event { found.append(update.source) }
        }
        #expect(found == [.homebrew])
    }

    @Test func brewFailureIsReported() async {
        let a = app("com.x.app", "X", version: "1.0", source: .homebrew, cask: "x")
        let brew = DemoHomebrewUpdates(outdatedOutput: "Error: Homebrew is broken")
        let checker = UpdateChecker(sparkle: DemoSparkleReader(), fetcher: DemoFeedFetcher(), homebrew: brew, mas: nil, osVersion: "27.2")
        let summary = await checker.checkToCompletion(apps: [a])
        #expect(summary.problems.first?.source == .homebrew)
        #expect(summary.problems.first?.message.contains("Homebrew is broken") == true)
    }
}

@Suite("Updates in Smart Scan")
struct UpdatesFindingTests {
    @Test func cardText() {
        let a = app("com.x.app", "X", version: "1.0", source: .homebrew, cask: "x")
        let b = app("com.y.app", "Y", version: "1.0")
        let finding = UpdatesFinding(updates: [
            AppUpdate(app: a, installedVersion: "1.0", availableVersion: "1.1", source: .homebrew, caskToken: "x"),
            AppUpdate(app: b, installedVersion: "1.0", availableVersion: "2.0", source: .sparkle),
        ])
        #expect(finding.card == SmartScanCardText(value: "2 updates", detail: "1 via Homebrew, 1 Sparkle."))
        #expect(UpdatesFinding(updates: []).card.value == "Up to date")
        #expect(UpdatesFinding(updates: [], problemCount: 1).card.detail.contains("could not be checked"))
    }

    @Test func snapshotCountsUpdatesAndDecodesOldData() throws {
        let a = app("com.x.app", "X", version: "1.0")
        var snapshot = SmartScanSnapshot(startedAt: Date(timeIntervalSince1970: 0), finishedAt: Date(timeIntervalSince1970: 10))
        snapshot.updates = UpdatesFinding(updates: [AppUpdate(app: a, installedVersion: "1.0", availableVersion: "1.1", source: .sparkle)])
        #expect(snapshot.attentionCount == 1)
        let data = try #require(snapshot.encoded())
        #expect(SmartScanSnapshot.decode(data) == snapshot)
        // A snapshot saved before WP9 has no "updates" key.
        let old = Data(#"{"finishedAt":"1970-01-01T00:00:10Z","startedAt":"1970-01-01T00:00:00Z"}"#.utf8)
        #expect(SmartScanSnapshot.decode(old)?.updates == nil)
        #expect(SmartScanSnapshot.decode(old) != nil)
    }
}
