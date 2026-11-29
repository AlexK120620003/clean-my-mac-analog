import Foundation
import Testing
@testable import CleanCoreKit

// WP3: app inventory, leftover matching, Homebrew parsing, removal plans.

private func app(_ bundleID: String, _ name: String, path: String? = nil, team: String? = nil,
                 alternates: [String] = [], executable: String? = nil, protected: Bool = false) -> InstalledApp {
    InstalledApp(url: URL(fileURLWithPath: path ?? "/Applications/\(name).app"), bundleID: bundleID, name: name,
                 alternateNames: alternates, executableName: executable, teamID: team,
                 source: protected ? .apple : .direct, isProtected: protected)
}

private func index(_ names: [(String, LeftoverLocation)], home: String = "/Users/t") -> LeftoverIndex {
    let root: (LeftoverLocation) -> LeftoverSearchRoot = { loc in
        LeftoverSearchRoot.standard.first { $0.location == loc && !$0.requiresAdmin }!
    }
    let entries = names.map { name, loc in
        LeftoverIndex.Entry(url: URL(fileURLWithPath: home + "/Library/x/" + name), name: name, root: root(loc))
    }
    return LeftoverIndex(entries: entries, inaccessible: [])
}

@Suite("LeftoverMatcher")
struct LeftoverMatcherTests {
    @Test func bundleIDMatchesAreHighConfidence() {
        let figma = app("com.figma.Desktop", "Figma")
        let result = LeftoverMatcher(apps: [figma]).assign(index([
            ("com.figma.Desktop", .caches),
            ("com.figma.Desktop.plist", .preferences),
            ("com.figma.Desktop.savedState", .savedState),
            ("com.figma.Desktop.3F2A1B7C-0000-4E21-9A61-6A8E1D0F55AA.plist", .preferences),
            ("com.figma.agent.plist", .launchAgents),
        ]))
        let matches = result.byApp[figma.id] ?? []
        #expect(matches.filter { $0.confidence == .high }.count == 4)
        // "com.figma.agent" shares only the vendor prefix with "com.figma.Desktop".
        #expect(matches.contains { $0.url.lastPathComponent == "com.figma.agent.plist" && $0.confidence == .low })
    }

    @Test func longestBundleIDWins() {
        let base = app("com.acme.editor", "Editor")
        let pro = app("com.acme.editor.pro", "Editor Pro")
        let result = LeftoverMatcher(apps: [base, pro]).assign(index([
            ("com.acme.editor.pro.plist", .preferences),
            ("com.acme.editor.plist", .preferences),
        ]))
        #expect(result.byApp[pro.id]?.map(\.url.lastPathComponent) == ["com.acme.editor.pro.plist"])
        #expect(result.byApp[base.id]?.map(\.url.lastPathComponent) == ["com.acme.editor.plist"])
    }

    @Test func groupContainers() {
        let telegram = app("ru.keepcoder.Telegram", "Telegram", team: "6N38VWS5BX")
        let docker = app("com.docker.docker", "Docker", team: "9BNSXJN65R")
        let result = LeftoverMatcher(apps: [telegram, docker]).assign(index([
            ("6N38VWS5BX.ru.keepcoder.Telegram", .groupContainers),
            ("group.com.docker", .groupContainers),
            ("9BNSXJN65R.shared", .groupContainers),
        ]))
        #expect(result.byApp[telegram.id]?.first?.confidence == .high)
        let dockerMatches = result.byApp[docker.id] ?? []
        #expect(dockerMatches.count == 2)
        #expect(dockerMatches.allSatisfy { $0.confidence == .low })
    }

    @Test func sharedTeamOrVendorIsAmbiguous() {
        let word = app("com.microsoft.Word", "Microsoft Word", team: "UBF8T346G9")
        let excel = app("com.microsoft.Excel", "Microsoft Excel", team: "UBF8T346G9")
        let result = LeftoverMatcher(apps: [word, excel]).assign(index([
            ("UBF8T346G9.Office", .groupContainers),
            ("com.microsoft.autoupdate2.plist", .preferences),
        ]))
        #expect(result.byApp[word.id] == nil)
        #expect(result.byApp[excel.id] == nil)
        #expect(result.unowned.count == 2)
    }

    @Test func nameMatchesAreLowConfidence() {
        let docker = app("com.docker.docker", "Docker")
        let vscode = app("com.microsoft.VSCode", "Visual Studio Code", alternates: ["Code"], executable: "Electron")
        let result = LeftoverMatcher(apps: [docker, vscode]).assign(index([
            ("Docker Desktop", .applicationSupport),
            ("Code", .applicationSupport),
            ("Electron", .applicationSupport),
            ("Dockerfile Linter", .applicationSupport),
        ]))
        #expect(result.byApp[docker.id]?.map(\.url.lastPathComponent) == ["Docker Desktop"])
        #expect(result.byApp[vscode.id]?.map(\.url.lastPathComponent) == ["Code"])
        #expect(result.byApp.values.flatMap { $0 }.allSatisfy { $0.confidence == .low })
        // Generic executable names never match.
        #expect(result.unowned.map(\.name).sorted() == ["Dockerfile Linter", "Electron"])
    }

    @Test func folderNamedAfterTheAppIsHighConfidence() {
        let claude = app("com.anthropic.claudefordesktop", "Claude")
        let result = LeftoverMatcher(apps: [claude]).assign(index([
            ("Claude", .applicationSupport),
            ("Claude", .caches),
            ("Claude Extras", .applicationSupport),
            ("Claude", .preferences),
        ]))
        let matches = result.byApp[claude.id] ?? []
        let high = matches.filter { $0.confidence == .high }.map(\.location)
        #expect(Set(high) == [.applicationSupport, .caches])
        #expect(matches.contains { $0.url.lastPathComponent == "Claude Extras" && $0.confidence == .low })
        #expect(matches.contains { $0.location == .preferences && $0.confidence == .low })
    }

    @Test func appleDataIsNeverALeftoverOfAThirdPartyApp() {
        let finderish = app("com.example.finder", "Finder Tools")
        let result = LeftoverMatcher(apps: [finderish]).assign(index([
            ("com.apple.finder.plist", .preferences),
            ("com.apple.Safari", .containers),
        ]))
        #expect(result.byApp.isEmpty)
        #expect(result.unowned.isEmpty)
    }

    @Test func ignoresGithubStyleVendors() {
        let wez = app("com.github.wez.wezterm", "WezTerm")
        let result = LeftoverMatcher(apps: [wez]).assign(index([
            ("com.github.someone.else.plist", .preferences),
            ("com.github.wez.wezterm.plist", .preferences),
        ]))
        #expect(result.byApp[wez.id]?.map(\.url.lastPathComponent) == ["com.github.wez.wezterm.plist"])
    }

    @Test func teamPrefixDetection() {
        #expect(LeftoverMatcher.splitTeamPrefix("UBF8T346G9.Office")?.0 == "UBF8T346G9")
        #expect(LeftoverMatcher.splitTeamPrefix("group.com.docker") == nil)
        #expect(LeftoverMatcher.splitTeamPrefix("1234567890.x") == nil) // digits only: not a team ID
        #expect(LeftoverMatcher.key(of: "com.x.app.savedState") == "com.x.app")
        #expect(LeftoverMatcher.key(of: "com.x.app.binarycookies") == "com.x.app")
    }
}

@Suite("HomebrewCaskParser")
struct HomebrewCaskParserTests {
    @Test func parsesAppsZapAndRenamedTargets() throws {
        let json = """
        {"formulae": [], "casks": [
          {"token": "visual-studio-code", "installed": "1.106.0",
           "artifacts": [{"app": ["Visual Studio Code.app"]}, {"binary": ["code"]},
                         {"zap": [{"trash": ["~/Library/Caches/com.microsoft.VSCode", "~/.vscode"], "rmdir": "~/Library/Foo"}]}]},
          {"token": "renamed", "installed": "1",
           "artifacts": [{"app": ["Source.app", {"target": "Target.app"}]}]},
          {"token": "--evil", "installed": "1", "artifacts": []}
        ]}
        """
        let casks = try HomebrewCaskParser.parse(Data(json.utf8))
        #expect(casks.map(\.token) == ["visual-studio-code", "renamed"])
        #expect(casks[0].appNames == ["Visual Studio Code.app"])
        #expect(casks[0].zapPaths == ["~/Library/Caches/com.microsoft.VSCode", "~/.vscode", "~/Library/Foo"])
        #expect(casks[1].appNames == ["Target.app"])
    }

    @Test func tokenValidation() {
        #expect(HomebrewCaskParser.isValidToken("visual-studio-code"))
        #expect(HomebrewCaskParser.isValidToken("homebrew/cask-versions/firefox@beta"))
        #expect(!HomebrewCaskParser.isValidToken("-rf"))
        #expect(!HomebrewCaskParser.isValidToken("a b"))
        #expect(!HomebrewCaskParser.isValidToken("a;rm"))
        #expect(HomebrewCommand.uninstall(cask: "firefox", zap: true) == "brew uninstall --cask --zap firefox")
    }
}

@Suite("AppScanner")
struct AppScannerTests {
    let now = Date(timeIntervalSince1970: 1_790_000_000)

    func demoScanner() -> (AppScanner, InMemoryFileSystem) {
        let fs = FakeHome.make(now: now)
        AppDemo.install(into: fs, now: now)
        let scanner = AppScanner(fileSystem: fs, reader: AppDemo.reader(home: fs.homeDirectory.path, now: now),
                                 homebrew: DemoHomebrew(fileSystem: fs))
        return (scanner, fs)
    }

    @Test func inventoryFindsAppsAndSources() async {
        let (scanner, _) = demoScanner()
        let apps = await scanner.installedApps()
        let byName = Dictionary(uniqueKeysWithValues: apps.map { ($0.name, $0) })
        #expect(apps.count == 8)
        #expect(byName["Telegram"]?.source == .appStore)
        #expect(byName["Visual Studio Code"]?.source == .homebrew)
        #expect(byName["Visual Studio Code"]?.homebrewCask?.token == "visual-studio-code")
        #expect(byName["Docker"]?.source == .direct)
        #expect(byName["Power BI Tools"]?.url.path == "/Users/alex/Applications/Power BI Tools.app")
        #expect(byName["Safari"]?.isProtected == true)
        #expect(byName["Mail"]?.isProtected == true)
        #expect(byName["Mail"]?.source == .apple)
    }

    @Test func fullScanReportsLeftovers() async throws {
        let (scanner, _) = demoScanner()
        var reports: [String: AppReport] = [:]
        var listed = 0
        var finished = false
        for try await event in scanner.scan() {
            switch event {
            case let .listed(apps): listed = apps.count
            case let .report(report): reports[report.app.name] = report
            case .finished: finished = true
            }
        }
        #expect(listed == 8 && reports.count == 8 && finished)

        let code = try #require(reports["Visual Studio Code"])
        let codeNames = code.leftovers.map(\.url.lastPathComponent)
        #expect(codeNames.contains("Code"))
        // "Code" matched only by name, but the cask's zap list upgrades it to high confidence.
        #expect(code.leftovers.first { $0.url.lastPathComponent == "Code" }?.confidence == .high)
        #expect(code.leftovers.allSatisfy { $0.confidence == .high })
        #expect(!codeNames.contains(".vscode")) // outside the leftover roots: left to brew
        #expect(code.bundleItem.sizeBytes > 600_000_000)

        let docker = try #require(reports["Docker"])
        let container = try #require(docker.leftovers.first { $0.location == .containers })
        #expect(container.confidence == .high && container.item.selectedByDefault)
        #expect(container.sizeBytes == 17_600_000_000)
        let daemon = try #require(docker.leftovers.first { $0.location == .launchDaemons })
        #expect(daemon.confidence == .low && daemon.item.requiresAdmin && !daemon.item.selectedByDefault)
        #expect(docker.leftovers.contains { $0.url.lastPathComponent == "Docker Desktop" && $0.confidence == .low })

        let safari = try #require(reports["Safari"])
        #expect(safari.leftovers.isEmpty && !safari.bundleItem.selectedByDefault)

        // Nobody claims Zoom's data or the shared Google folder.
        let claimed = Set(reports.values.flatMap(\.leftovers).map(\.url.lastPathComponent))
        #expect(!claimed.contains("zoom.us") && !claimed.contains("Google"))
    }

    @Test func uninstallAndResetPlans() async throws {
        let (scanner, _) = demoScanner()
        let apps = await scanner.installedApps()
        let parallels = try #require(apps.first { $0.name == "Parallels Desktop" })
        let assignment = LeftoverMatcher(apps: apps).assign(scanner.buildIndex())
        let report = scanner.report(for: parallels, matches: assignment.byApp[parallels.id] ?? [])
        let all = Set(report.leftovers.map(\.id))

        let uninstall = AppRemovalPlan.items(for: report, selected: all, kind: .uninstall)
        #expect(uninstall.first?.url == parallels.url)
        #expect(uninstall.count == report.leftovers.count + 1)
        #expect(AppRemovalPlan.launchAgentsToUnload(in: uninstall).map(\.lastPathComponent) == ["com.parallels.desktop.launch.plist"])

        let reset = AppRemovalPlan.items(for: report, selected: all, kind: .reset)
        #expect(!reset.contains { $0.url == parallels.url })
        #expect(!reset.contains { $0.categoryID.hasSuffix("launchAgents") })
        #expect(!reset.isEmpty)
    }

    @Test func removalGoesThroughSafeRemoverToTrash() async throws {
        let (scanner, fs) = demoScanner()
        let apps = await scanner.installedApps()
        let figma = try #require(apps.first { $0.name == "Figma" })
        let assignment = LeftoverMatcher(apps: apps).assign(scanner.buildIndex())
        let report = scanner.report(for: figma, matches: assignment.byApp[figma.id] ?? [])
        let items = AppRemovalPlan.items(for: report, selected: Set(report.leftovers.map(\.id)), kind: .uninstall)

        let log = InMemoryOperationLog()
        let remover = SafeRemover(fileSystem: fs, operations: fs, policy: scanner.removalPolicy(), log: log)
        let dry = await remover.remove(RemoveRequest(items: items, dryRun: true))
        #expect(dry.succeeded.count == items.count && fs.trashed.isEmpty)

        let report2 = await remover.remove(RemoveRequest(items: items, dryRun: false))
        #expect(report2.failed.isEmpty)
        #expect(Set(fs.trashed) == Set(items.map(\.url.path)))
        #expect(!fs.exists(figma.url))
        #expect(try log.readAll().last?.module == .uninstaller)
    }

    @Test func policyRefusesProtectedAndForeignPaths() {
        let (scanner, _) = demoScanner()
        let policy = scanner.removalPolicy()
        #expect(policy.check(URL(fileURLWithPath: "/Applications/Figma.app"), mode: .trash).isAllowed)
        #expect(policy.check(URL(fileURLWithPath: "/Users/alex/Applications/Power BI Tools.app"), mode: .trash).isAllowed)
        #expect(!policy.check(URL(fileURLWithPath: "/System/Applications/Mail.app"), mode: .trash).isAllowed)
        #expect(!policy.check(URL(fileURLWithPath: "/Applications/Utilities/Terminal.app"), mode: .trash).isAllowed)
        #expect(!policy.check(URL(fileURLWithPath: "/Applications"), mode: .trash).isAllowed)
        #expect(!policy.check(URL(fileURLWithPath: "/Users/alex/Library/Preferences"), mode: .trash).isAllowed)
        #expect(!policy.check(URL(fileURLWithPath: "/Users/alex/Documents/thesis.docx"), mode: .trash).isAllowed)
    }

    @Test func protectedAppsYieldNoRemovableItems() async throws {
        let (scanner, _) = demoScanner()
        let apps = await scanner.installedApps()
        let mail = try #require(apps.first { $0.name == "Mail" })
        let report = scanner.report(for: mail, matches: [])
        #expect(AppRemovalPlan.items(for: report, selected: [report.bundleItem.id], kind: .uninstall).isEmpty)
    }

    @Test func bundleWalkSkipsSymlinksAndNestedApps() {
        let fs = InMemoryFileSystem(home: "/Users/t")
        fs.addFile("/Applications/A.app/Contents/Info.plist", size: 1)
        fs.addFile("/Applications/A.app/Contents/Helpers/Nested.app/Contents/Info.plist", size: 1)
        fs.addFile("/Applications/Vendor/B.app/Contents/Info.plist", size: 1)
        fs.addFile("/Applications/Vendor/Deeper/C.app/Contents/Info.plist", size: 1)
        fs.addSymlink("/Applications/Link.app")
        let scanner = AppScanner(fileSystem: fs, reader: DemoMetadataReader(byPath: [:]), homebrew: nil)
        #expect(scanner.bundleURLs().map(\.path) == ["/Applications/A.app", "/Applications/Vendor/B.app"])
    }
}
