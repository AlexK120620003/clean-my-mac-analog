import Foundation
import Testing
@testable import CleanCoreKit

// Browsers screen: tab parsing and duplicates, process attribution, extension reading.

private struct FileContents: PrivacyDataReader {
    let files: [String: String]
    func sqliteCount(database: URL, query: String) -> Int? { nil }
    func contents(of url: URL) -> Data? { files[url.path].map { Data($0.utf8) } }
}

private func tab(_ url: String, window: String = "1", id: String, index: Int = 1, title: String = "") -> BrowserTab {
    BrowserTab(browserID: "chrome", windowID: window, tabID: id, index: index, title: title, url: url)
}

@Suite("Browser tabs")
struct BrowserTabTests {
    @Test func parsesChromiumOutput() throws {
        let output = #"[{"w":"1234","a":2,"t":[["11","https://www.github.com/a","GitHub"],["12","chrome://settings/","Settings"]]},{"w":"99","a":0,"t":[["7","https://x.dev/","Tab\twith\nbreaks"]]}]"#
        let tabs = try BrowserTabScripts.parse(output, browserID: "chrome")
        #expect(tabs.count == 3)
        #expect(tabs[0].windowID == "1234" && tabs[0].tabID == "11" && tabs[0].index == 1 && !tabs[0].isActive)
        #expect(tabs[1].isActive && tabs[1].isInternal)
        #expect(tabs[2].title == "Tab\twith\nbreaks")
        #expect(tabs[0].host == "github.com")
        #expect(tabs[1].host == "chrome://settings")
    }

    @Test func notRunningAndGarbage() {
        #expect(throws: BrowserTabError.notRunning) { try BrowserTabScripts.parse("NOT_RUNNING\n", browserID: "safari") }
        #expect(throws: BrowserTabError.self) { try BrowserTabScripts.parse("execution error", browserID: "safari") }
    }

    @Test func scriptErrors() {
        #expect(BrowserTabError.from(scriptError: "execution error: Not authorized to send Apple events to Google Chrome. (-1743)") == .notAllowed)
        #expect(BrowserTabError.from(scriptError: "Application isn't running. (-600)") == .notRunning)
        #expect(BrowserTabError.from(scriptError: "  ") == .failed("The browser did not answer."))
    }

    @Test func duplicatesIgnoreFragmentsAndKeepFirst() {
        let tabs = [tab("https://a.com/x#one", id: "1"), tab("https://b.com/", id: "2"), tab("https://a.com/x#two", id: "3"),
                    tab("https://b.com/", window: "2", id: "4"), tab("", id: "5"), tab("", id: "6")]
        #expect(TabAnalysis.duplicates(tabs).map(\.tabID) == ["3", "4"])
    }

    @Test func topSites() {
        let tabs = [tab("https://a.com/1", id: "1"), tab("https://www.a.com/2", id: "2"), tab("https://c.com/", id: "3"), tab("https://b.com/", id: "4")]
        let sites = TabAnalysis.topSites(tabs, limit: 2)
        #expect(sites.map(\.host) == ["a.com", "b.com"])
        #expect(sites.first?.count == 2)
    }

    @Test func closeArgumentRoundTrips() throws {
        let json = BrowserTabScripts.closeArgument([tab("https://a.com/\"q\"", window: "5", id: "9", index: 3)])
        let rows = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[Any]])
        #expect(rows.first?[0] as? String == "5")
        #expect(rows.first?[1] as? String == "9")
        #expect(rows.first?[3] as? String == "https://a.com/\"q\"")
    }

    @Test func scriptingSupport() {
        func of(_ id: String) -> TabScripting? { BrowserDefinition.all.first { $0.id == id }.flatMap(TabScripting.of) }
        #expect(of("chrome") == .chromium)
        #expect(of("safari") == .safari)
        #expect(of("arc") == .arc)
        #expect(of("firefox") == nil)
        #expect(of("opera") == nil)
    }
}

@Suite("Browser processes")
struct BrowserProcessTests {
    private func process(_ pid: Int32, _ name: String, path: String?, memory: Int64? = 100, cpu: Double? = 0.1) -> ProcessEntry {
        ProcessEntry(pid: pid, name: name, executablePath: path, uid: 501, userName: "alex", cpu: cpu, memoryBytes: memory, isOwnedByCurrentUser: true)
    }

    @Test func classifiesHelpers() {
        #expect(BrowserProcessKind.classify(name: "Google Chrome Helper (Renderer)", isMain: false) == .renderer)
        #expect(BrowserProcessKind.classify(name: "Google Chrome Helper (Aperitif Renderer)", isMain: false) == .renderer)
        #expect(BrowserProcessKind.classify(name: "Google Chrome Helper (GPU)", isMain: false) == .gpu)
        #expect(BrowserProcessKind.classify(name: "com.apple.WebKit.WebContent", isMain: false) == .renderer)
        #expect(BrowserProcessKind.classify(name: "com.apple.WebKit.GPU", isMain: false) == .gpu)
        #expect(BrowserProcessKind.classify(name: "plugin-container", isMain: false) == .renderer)
        #expect(BrowserProcessKind.classify(name: "Google Chrome Helper (Plugin)", isMain: false) == .plugin)
        #expect(BrowserProcessKind.classify(name: "com.apple.WebKit.Networking", isMain: false) == .utility)
        #expect(BrowserProcessKind.classify(name: "Google Chrome", isMain: true) == .main)
    }

    @Test func matchesByBundleAndResponsibility() {
        let app = "/Applications/Google Chrome.app"
        let all = [
            process(10, "Google Chrome", path: "\(app)/Contents/MacOS/Google Chrome", memory: 300),
            process(11, "Google Chrome Helper (Renderer)", path: "\(app)/Contents/Frameworks/X.framework/Helpers/H.app/Contents/MacOS/H", memory: 900),
            process(12, "Google Chrome Helper (GPU)", path: "\(app)/Contents/Frameworks/G", memory: nil, cpu: nil),
            process(13, "Google Chrome Canary", path: "/Applications/Google Chrome Canary.app/Contents/MacOS/x"),
            process(14, "com.apple.WebKit.WebContent", path: "/System/Library/Frameworks/WebKit.framework/XPCServices/W"),
        ]
        let usage = BrowserProcessMatcher.usage(appPath: app, mainPIDs: [10], processes: all, responsiblePID: { _ in nil })
        #expect(usage.processes.map(\.id) == [10, 11, 12])
        #expect(usage.isRunning)
        #expect(usage.memoryBytes == 1200)
        #expect(abs((usage.cpu ?? 0) - 0.2) < 0.0001)

        let safari = BrowserProcessMatcher.usage(appPath: "/Applications/Safari.app", mainPIDs: [20],
                                                 processes: all + [process(20, "Safari", path: "/Applications/Safari.app/Contents/MacOS/Safari")],
                                                 responsiblePID: { $0 == 14 ? 20 : nil })
        #expect(safari.processes.map(\.id) == [20, 14])
        #expect(safari.processes(.renderer).count == 1)
    }
}

@Suite("Browser extensions")
struct BrowserExtensionTests {
    let home = "/Users/alex"

    @Test func readsChromiumExtensions() throws {
        let fs = InMemoryFileSystem(home: home)
        let profile = "\(home)/Library/Application Support/Google/Chrome/Default"
        fs.addDirectory(profile)
        fs.addFile("\(profile)/Preferences", size: 10)
        // Two versions on disk: the newer one is live.
        fs.addFile("\(profile)/Extensions/aaa/1.9.0_0/manifest.json", size: 1_000)
        fs.addFile("\(profile)/Extensions/aaa/1.10.0_0/manifest.json", size: 2_000)
        fs.addFile("\(profile)/Extensions/aaa/1.10.0_0/_locales/en/messages.json", size: 100)
        fs.addFile("\(profile)/Extensions/bbb/2.0_0/manifest.json", size: 500)
        fs.addFile("\(profile)/Extensions/ccc/1_0/manifest.json", size: 500)
        fs.addDirectory("\(profile)/Extensions/Temp")
        let reader = FileContents(files: [
            "\(profile)/Extensions/aaa/1.9.0_0/manifest.json": #"{"name":"Old","version":"1.9.0"}"#,
            "\(profile)/Extensions/aaa/1.10.0_0/manifest.json": #"{"name":"__MSG_appName__","version":"1.10.0","default_locale":"en","content_scripts":[{"matches":["<all_urls>"]}]}"#,
            "\(profile)/Extensions/aaa/1.10.0_0/_locales/en/messages.json": #"{"AppName":{"message":"Ad Blocker"}}"#,
            "\(profile)/Extensions/bbb/2.0_0/manifest.json": #"{"name":"Dark Theme","version":"2.0","theme":{}}"#,
            "\(profile)/Extensions/ccc/1_0/manifest.json": #"{"name":"Tab Saver","version":"1","permissions":["tabs","https://example.com/*"]}"#,
            "\(profile)/Preferences": #"{"extensions":{"settings":{"aaa":{"disable_reasons":[],"location":1},"bbb":{"state":0},"ccc":{"disable_reasons":[1]}}}}"#,
        ])
        let locator = BrowserLocator(fileSystem: fs, reader: reader)
        let chrome = try #require(BrowserDefinition.all.first { $0.id == "chrome" })
        let list = BrowserExtensionReader(locator: locator).extensions(for: chrome)
        #expect(list.map(\.name) == ["Ad Blocker", "Dark Theme", "Tab Saver"])
        let ad = list[0]
        #expect(ad.version == "1.10.0" && ad.isEnabled == true && ad.hasAllSitesAccess && ad.kind == .addOn)
        #expect(ad.sizeBytes == 3_100)
        #expect(list[1].kind == .theme && list[1].isEnabled == false)
        #expect(list[2].isEnabled == false && !list[2].hasAllSitesAccess)
    }

    @Test func readsFirefoxAddOns() throws {
        let fs = InMemoryFileSystem(home: home)
        let profile = "\(home)/Library/Application Support/Firefox/Profiles/x7k2.default-release"
        fs.addFile("\(profile)/prefs.js", size: 10)
        fs.addFile("\(profile)/extensions.json", size: 10)
        fs.addFile("\(profile)/extensions/ublock@x.xpi", size: 4_000)
        let json = """
        {"addons":[
          {"id":"ublock@x","type":"extension","location":"app-profile","active":true,"version":"1.6","path":"\(profile)/extensions/ublock@x.xpi",
           "defaultLocale":{"name":"uBlock Origin"},"userPermissions":{"permissions":["storage"],"origins":["<all_urls>"]}},
          {"id":"builtin@mozilla","type":"extension","location":"app-builtin","active":true,"defaultLocale":{"name":"Built-in"}},
          {"id":"dict@x","type":"dictionary","location":"app-profile","active":true,"defaultLocale":{"name":"Dict"}}
        ]}
        """
        let locator = BrowserLocator(fileSystem: fs, reader: FileContents(files: ["\(profile)/extensions.json": json]))
        let list = BrowserExtensionReader(locator: locator).extensions(for: .firefox)
        #expect(list.count == 1)
        #expect(list.first?.name == "uBlock Origin" && list.first?.hasAllSitesAccess == true && list.first?.isEnabled == true)
        #expect(list.first?.profile == "default-release" && list.first?.sizeBytes == 4_000)
    }

    @Test func parsesPluginkit() {
        let output = """
             com.doukan.darker.Extension(1.9)
        \t            Path = /Applications/darker.app/Contents/PlugIns/darker Extension.appex
        \t            UUID = 57029DA9-7D25-43EA-B05A-93E40F2C9E4D
        \t    Display Name = darker Extension
        \t     Parent Name = darker

        +    com.samuellaska.AdBuster.Safety(13.2.1)
        \t            Path = /Applications/AdBlock Pro.app/Contents/PlugIns/Safety.appex
        \t    Display Name = 4. Safety

         (2 plug-ins)
        """
        let list = SafariExtensionList.parse(output)
        #expect(list.map(\.extensionID) == ["com.doukan.darker.Extension", "com.samuellaska.AdBuster.Safety"])
        #expect(list.map(\.name) == ["darker Extension", "4. Safety"])
        #expect(list.map(\.containingApp) == ["darker", "AdBlock Pro"])
        #expect(list.first?.version == "1.9")
    }

    @Test func versionOrder() {
        #expect(BrowserExtensionReader.versionLess("1.9.9_0", "1.10.0_0"))
        #expect(!BrowserExtensionReader.versionLess("2.0_1", "2.0_0"))
    }
}

/// Scripted answers: each call takes the next one, the last one repeats.
private final class ScriptedAutomation: BrowserAutomation, @unchecked Sendable {
    var running: [Bool]
    var accesses: [AutomationAccess]
    var reads: [Result<[BrowserTab], BrowserTabError>]
    private(set) var readCalls = 0

    init(running: [Bool] = [true], accesses: [AutomationAccess] = [.allowed], reads: [Result<[BrowserTab], BrowserTabError>] = [.success([])]) {
        self.running = running
        self.accesses = accesses
        self.reads = reads
    }

    private func next<T>(_ list: inout [T]) -> T { list.count > 1 ? list.removeFirst() : list[0] }

    func appPath(bundleID: String) -> String? { "/Applications/Safari.app" }
    func runningPIDs(bundleID: String) -> [Int32] { next(&running) ? [42] : [] }
    func access(bundleID: String, ask: Bool) -> AutomationAccess { next(&accesses) }
    func tabs(_ browser: BrowserDefinition) throws -> [BrowserTab] {
        readCalls += 1
        return try next(&reads).get()
    }
    func close(_ tabs: [BrowserTab], in browser: BrowserDefinition) throws -> Int { 0 }
    func reopen(_ urls: [String], in browser: BrowserDefinition) {}
    func openExtensionsPage(_ browser: BrowserDefinition) throws {}
    func responsiblePID(_ pid: Int32) -> Int32? { nil }
    func safariExtensions() -> [BrowserExtension] { [] }
}

@Suite("Browser tab reader")
struct BrowserTabReaderTests {
    private let safari = BrowserDefinition.all.first { $0.id == "safari" }!
    private let one = [BrowserTab(browserID: "safari", windowID: "1", tabID: "1", index: 1, title: "A", url: "https://a.dev/")]

    private func read(_ automation: ScriptedAutomation, attempts: Int = 3) async -> TabsReadOutcome {
        await BrowserTabReader.read(safari, automation: automation, ask: false, attempts: attempts, pause: .milliseconds(1))
    }

    @Test func notRunningOnlyWhenTheProcessListSaysSo() async {
        #expect(await read(ScriptedAutomation(running: [false])) == .access(.notRunning))
    }

    @Test func retriesWhenAppleEventsSayNotRunningForARunningBrowser() async {
        // The permission check answers procNotFound once, then the script answers -600 once.
        let automation = ScriptedAutomation(accesses: [.notRunning, .allowed], reads: [.failure(.notRunning), .success(one)])
        #expect(await read(automation) == .tabs(one))
        #expect(automation.readCalls == 2)
    }

    @Test func runningButSilentIsAFailureNotNotRunning() async {
        let outcome = await read(ScriptedAutomation(accesses: [.notRunning]))
        guard case .failed(let message) = outcome else { Issue.record("expected .failed, got \(outcome)"); return }
        #expect(message.contains("Safari is running"))
    }

    @Test func quitBetweenTriesIsNotRunning() async {
        #expect(await read(ScriptedAutomation(running: [true, false], accesses: [.notRunning])) == .access(.notRunning))
    }

    @Test func permissionAnswersAreNotRetried() async {
        let denied = ScriptedAutomation(accesses: [.denied])
        #expect(await read(denied) == .access(.denied))
        #expect(await read(ScriptedAutomation(accesses: [.notDetermined])) == .access(.notDetermined))
        #expect(await read(ScriptedAutomation(reads: [.failure(.notAllowed)])) == .access(.denied))
        #expect(denied.readCalls == 0)
    }

    @Test func unsupportedBrowser() async {
        let firefox = BrowserDefinition.all.first { $0.id == "firefox" }!
        #expect(await BrowserTabReader.read(firefox, automation: ScriptedAutomation(), ask: false) == .access(.unsupported))
    }
}
