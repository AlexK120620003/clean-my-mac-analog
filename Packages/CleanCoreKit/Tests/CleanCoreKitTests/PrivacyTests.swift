import Foundation
import Testing
@testable import CleanCoreKit

/// Records launches, answers per executable.
private final class RecordingProcessRunner: ProcessRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var _launches: [[String]] = []
    let status: Int32
    let output: String

    init(status: Int32 = 0, output: String = "") {
        self.status = status
        self.output = output
    }

    var launches: [[String]] { lock.withLock { _launches } }

    func run(_ executable: String, _ arguments: [String]) async throws -> ProcessResult {
        lock.withLock { _launches.append([executable] + arguments) }
        return ProcessResult(status: status, output: output)
    }
}

private func demoHome() -> InMemoryFileSystem {
    let fs = FakeHome.makeWithJunk()
    PrivacyDemo.install(into: fs)
    return fs
}

@Suite("Privacy: browsers")
struct BrowserLocatorTests {
    @Test func findsInstalledBrowsersInCatalogOrder() {
        let reports = BrowserLocator(fileSystem: demoHome(), reader: PrivacyDemo.Reader()).scan()
        #expect(reports.map(\.id) == ["safari", "chrome", "arc", "firefox"])
    }

    @Test func chromiumProfilesAndKinds() throws {
        let fs = demoHome()
        let chrome = try #require(BrowserLocator(fileSystem: fs, reader: PrivacyDemo.Reader()).report(for: BrowserDefinition.all[1]))
        #expect(chrome.profiles.map(\.folderName) == ["Default", "Profile 1"])
        #expect(chrome.kinds == [.history, .downloads, .cookies, .cache, .autofill])
        #expect(chrome.count(.history) == 42_118 + 3_204)
        #expect(chrome.editsInPlace(.downloads))
        #expect(!chrome.editsInPlace(.history))

        let history = chrome.items(.history).first { $0.profile == "Default" }!
        let names = history.files.map(\.url.lastPathComponent)
        #expect(names.contains("History") && names.contains("Visited Links") && names.contains("Top Sites"))
        // Bookmarks, passwords and preferences are never part of any kind.
        let all = chrome.profiles.flatMap(\.items).flatMap(\.files).map(\.url.lastPathComponent)
        #expect(!all.contains("Bookmarks") && !all.contains("Login Data") && !all.contains("Preferences"))

        let cache = chrome.items(.cache).first { $0.profile == "Default" }!
        #expect(cache.files.contains { $0.url.path == "/Users/alex/Library/Caches/Google/Chrome/Default/Cache" })
        #expect(chrome.bytes(.cache) >= 640_000_000)
    }

    @Test func profileOrderIsNumeric() {
        let names = ["Profile 10", "Profile 2", "Default"].sorted { BrowserLocator.profileOrder($0) < BrowserLocator.profileOrder($1) }
        #expect(names == ["Default", "Profile 2", "Profile 10"])
    }

    @Test func operaKeepsItsProfileInTheRootFolder() throws {
        let fs = InMemoryFileSystem(home: "/Users/t")
        fs.addFile("/Users/t/Library/Application Support/com.operasoftware.Opera/History", size: 100)
        fs.addFile("/Users/t/Library/Caches/com.operasoftware.Opera/Cache/blob", size: 50)
        let opera = try #require(BrowserDefinition.all.first { $0.id == "opera" })
        let report = try #require(BrowserLocator(fileSystem: fs, reader: NullPrivacyDataReader()).report(for: opera))
        #expect(report.profiles.map(\.folderName) == ["Default"])
        #expect(report.items(.cache).first?.files.map(\.url.path) == ["/Users/t/Library/Caches/com.operasoftware.Opera/Cache"])
    }

    @Test func firefoxHistoryIsEditedInPlaceAndKeepsBookmarks() throws {
        let firefox = try #require(BrowserLocator(fileSystem: demoHome(), reader: PrivacyDemo.Reader()).report(for: .firefox))
        #expect(firefox.profiles.first?.displayName == "default-release")
        let history = try #require(firefox.items(.history).first)
        #expect(history.files.isEmpty)
        let job = try #require(history.sql)
        #expect(job.database.lastPathComponent == "places.sqlite")
        #expect(job.statements.contains { $0.sql.contains("moz_bookmarks") })
        #expect(!job.statements.contains { $0.table == "moz_bookmarks" && $0.sql.hasPrefix("DELETE") })
        #expect(firefox.kinds == [.history, .cookies, .cache, .autofill])
    }

    @Test func firefoxDisplayName() {
        #expect(BrowserLocator.firefoxDisplayName("x7k2p9qa.default-release") == "default-release")
        #expect(BrowserLocator.firefoxDisplayName("plain") == "plain")
    }

    @Test func safariWithoutFullDiskAccessIsListedButLocked() throws {
        let fs = InMemoryFileSystem(home: "/Users/t")
        fs.addDirectory("/Users/t/Library/Safari", readable: false)
        let safari = try #require(BrowserLocator(fileSystem: fs, reader: NullPrivacyDataReader()).report(for: .safari))
        #expect(!safari.isAccessible)
        #expect(safari.kinds.isEmpty)
    }

    @Test func safariKinds() throws {
        let safari = try #require(BrowserLocator(fileSystem: demoHome(), reader: PrivacyDemo.Reader()).report(for: .safari))
        #expect(safari.isAccessible)
        #expect(safari.kinds == [.history, .downloads, .cookies, .cache])
        #expect(safari.count(.cookies) == 1_214)
        #expect(safari.count(.downloads) == 312)
    }

    @Test func supportFolderWithoutProfilesIsNotABrowser() {
        let fs = InMemoryFileSystem(home: "/Users/t")
        fs.addFile("/Users/t/Library/Application Support/Vivaldi/NativeMessagingHosts/x.json", size: 1)
        #expect(BrowserLocator(fileSystem: fs, reader: NullPrivacyDataReader()).scan().isEmpty)
    }

    @Test func lockedChromiumFolderNeedsFullDiskAccess() throws {
        let fs = InMemoryFileSystem(home: "/Users/t")
        fs.addDirectory("/Users/t/Library/Application Support/Google/Chrome", readable: false)
        let reports = BrowserLocator(fileSystem: fs, reader: NullPrivacyDataReader()).scan()
        #expect(reports.map(\.id) == ["chrome"])
        #expect(reports.first?.isAccessible == false)
    }

    @Test func missingBrowsersAreSkipped() {
        let fs = InMemoryFileSystem(home: "/Users/t")
        #expect(BrowserLocator(fileSystem: fs, reader: NullPrivacyDataReader()).scan().isEmpty)
    }

    @Test func risksMatchTheBrief() {
        #expect(BrowserDataKind.cache.risk == .safe)
        #expect(BrowserDataKind.cookies.risk == .caution)
        #expect(BrowserDataKind.history.risk == .review)
    }
}

@Suite("Privacy: cleanup")
struct BrowserCleanupTests {
    @Test func historyFileMakesDownloadsEditRedundant() throws {
        let fs = demoHome()
        let chrome = try #require(BrowserLocator(fileSystem: fs, reader: PrivacyDemo.Reader()).report(for: BrowserDefinition.all[1]))
        let plan = BrowserCleanupPlan(items: chrome.items(.history) + chrome.items(.downloads) + chrome.items(.autofill))
        #expect(plan.sqlJobs.allSatisfy { $0.database.lastPathComponent == "Web Data" })
        #expect(plan.sqlJobs.count == 2)
        #expect(plan.fileItems.allSatisfy { $0.moduleID == .privacy && $0.mode == .trash })
    }

    @Test func dryRunTouchesNothingButLogs() async throws {
        let fs = demoHome()
        let log = InMemoryOperationLog()
        let sqlite = PrivacyDemo.SQLiteCleaner()
        let chrome = try #require(BrowserLocator(fileSystem: fs, reader: PrivacyDemo.Reader()).report(for: BrowserDefinition.all[1]))
        let plan = BrowserCleanupPlan(items: chrome.items(.cookies) + chrome.items(.autofill))
        let report = await BrowserCleaner(fileSystem: fs, operations: fs, sqlite: sqlite, log: log).clean(plan, dryRun: true)
        #expect(report.dryRun)
        #expect(report.files.succeeded.count == plan.fileItems.count)
        #expect(report.sqlSucceeded.count == 2)
        #expect(fs.trashed.isEmpty)
        #expect(sqlite.jobs.isEmpty)
        let records = try log.readAll()
        #expect(records.count == 2)
        #expect(records.allSatisfy { $0.module == .privacy && $0.dryRun })
    }

    @Test func realRunTrashesFilesAndEditsDatabases() async throws {
        let fs = demoHome()
        let sqlite = PrivacyDemo.SQLiteCleaner()
        let firefox = try #require(BrowserLocator(fileSystem: fs, reader: PrivacyDemo.Reader()).report(for: .firefox))
        let plan = BrowserCleanupPlan(items: firefox.items(.history) + firefox.items(.cookies))
        let report = await BrowserCleaner(fileSystem: fs, operations: fs, sqlite: sqlite, log: nil).clean(plan, dryRun: false)
        #expect(report.failureCount == 0)
        #expect(fs.trashed.contains { $0.hasSuffix("cookies.sqlite") })
        #expect(sqlite.jobs.map(\.label) == ["Firefox history"])
        #expect(report.files.canUndo)
    }

    @Test func databaseFailureIsReported() async throws {
        let fs = demoHome()
        let firefox = try #require(BrowserLocator(fileSystem: fs, reader: PrivacyDemo.Reader()).report(for: .firefox))
        let plan = BrowserCleanupPlan(items: firefox.items(.history))
        let report = await BrowserCleaner(fileSystem: fs, operations: fs, sqlite: PrivacyDemo.SQLiteCleaner(failWith: "database is locked"), log: nil)
            .clean(plan, dryRun: false)
        #expect(report.sqlFailed.count == 1)
        #expect(report.firstFailureMessage == "database is locked")
    }

    @Test func policyAllowsOnlyPlannedFiles() throws {
        let fs = demoHome()
        let chrome = try #require(BrowserLocator(fileSystem: fs, reader: PrivacyDemo.Reader()).report(for: BrowserDefinition.all[1]))
        let plan = BrowserCleanupPlan(items: chrome.items(.cookies))
        let policy = plan.policy(home: "/Users/alex", exclusions: [])
        #expect(policy.check(URL(fileURLWithPath: "/Users/alex/Library/Application Support/Google/Chrome/Default/Network/Cookies"), mode: .trash).isAllowed)
        #expect(!policy.check(URL(fileURLWithPath: "/Users/alex/Library/Application Support/Google/Chrome/Default/Bookmarks"), mode: .trash).isAllowed)
        #expect(!policy.check(URL(fileURLWithPath: "/Users/alex/Library/Application Support/Google/Chrome/Default"), mode: .trash).isAllowed)
    }
}

@Suite("Privacy: parsers")
struct PrivacyParserTests {
    @Test func binaryCookies() {
        // Two pages: 2 cookies and 3 cookies. Page = header, count (LE), padding.
        func page(_ count: UInt8) -> [UInt8] { [0, 0, 1, 0, count, 0, 0, 0] + [UInt8](repeating: 0, count: 8) }
        let pages = [page(2), page(3)]
        var bytes: [UInt8] = Array("cook".utf8) + [0, 0, 0, 2]
        for p in pages { bytes += [0, 0, 0, UInt8(p.count)] }
        for p in pages { bytes += p }
        #expect(PrivacyParsers.binaryCookiesCount(Data(bytes)) == 5)
        #expect(PrivacyParsers.binaryCookiesCount(Data("nope".utf8)) == nil)
        #expect(PrivacyParsers.binaryCookiesCount(Data(Array("cook".utf8) + [0, 0, 0, 9])) == nil)
    }

    @Test func plistArray() throws {
        let data = try PropertyListSerialization.data(fromPropertyList: ["DownloadHistory": [["a": 1], ["b": 2]]], format: .xml, options: 0)
        #expect(PrivacyParsers.plistArrayCount(data, key: "DownloadHistory") == 2)
        #expect(PrivacyParsers.plistArrayCount(data, key: "Other") == nil)
    }

    @Test func sharedFileList() throws {
        let archive: [String: Any] = [
            "$archiver": "NSKeyedArchiver",
            "$objects": ["$null", ["Bookmark": Data([1, 2]), "uuid": "a"], ["Bookmark": Data([3]), "uuid": "b"], ["items": "x"]],
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: archive, format: .xml, options: 0)
        #expect(PrivacyParsers.sharedFileListCount(data) == 2)
    }
}

@Suite("Privacy: TCC")
struct TCCTests {
    private func service(processRunner: ProcessRunning = RecordingProcessRunner(), privileged: PrivilegedRunner = SimulatedPrivilegedRunner(),
                         log: OperationLogging? = nil, failSystem: Bool = false) -> TCCPermissions {
        TCCPermissions(reader: PrivacyDemo.TCCReader(failSystem: failSystem), processRunner: processRunner, privileged: privileged,
                       log: log, home: URL(fileURLWithPath: "/Users/alex"))
    }

    @Test func groupsFollowTheCatalog() {
        let snapshot = service().snapshot()
        let titles = snapshot.groups.map(\.service.title)
        #expect(Array(titles.prefix(5)) == ["Camera", "Microphone", "Screen Recording", "Full Disk Access", "Accessibility"])
        #expect(titles.contains("Automation"))
        #expect(snapshot.userError == nil && snapshot.systemError == nil)
    }

    @Test func authValues() {
        #expect(TCCAuthorization(authValue: 0) == .denied)
        #expect(TCCAuthorization(authValue: 2) == .allowed)
        #expect(TCCAuthorization(authValue: 3) == .limited)
        #expect(TCCAuthorization(authValue: 9) == .unknown)
    }

    @Test func unknownServicesGetAReadableName() {
        let info = TCCServiceInfo.info(for: "kTCCServiceSomethingNew")
        #expect(info.title == "SomethingNew")
        #expect(info.resetName == "SomethingNew")
        #expect(info.settingsURL == "x-apple.systempreferences:com.apple.preference.security")
        #expect(TCCServiceInfo.info(for: "kTCCServiceCamera").settingsURL.hasSuffix("?Privacy_Camera"))
    }

    @Test func missingSystemAccessIsReported() {
        let snapshot = service(failSystem: true).snapshot()
        #expect(snapshot.systemError == .noAccess)
        #expect(snapshot.needsFullDiskAccess)
        #expect(!snapshot.entries.isEmpty)
    }

    @Test func userDecisionResetsWithoutPassword() async throws {
        let runner = RecordingProcessRunner()
        let privileged = SimulatedPrivilegedRunner()
        let entry = try #require(service().snapshot().entries.first { $0.service.title == "Camera" && $0.client == "us.zoom.xos" })
        _ = try await service(processRunner: runner, privileged: privileged).reset(entry, dryRun: false)
        #expect(runner.launches == [["/usr/bin/tccutil", "reset", "Camera", "us.zoom.xos"]])
        #expect(privileged.calls.isEmpty)
    }

    @Test func systemDecisionUsesThePrivilegedRunner() async throws {
        let runner = RecordingProcessRunner()
        let privileged = SimulatedPrivilegedRunner()
        let entry = try #require(service().snapshot().entries.first { $0.service.title == "Screen Recording" })
        _ = try await service(processRunner: runner, privileged: privileged).reset(entry, dryRun: false)
        #expect(runner.launches.isEmpty)
        #expect(privileged.calls.first?.commands.first?.shellLine == "/usr/bin/tccutil reset ScreenCapture \(entry.client)")
    }

    @Test func dryRunAndPathClients() async throws {
        let runner = RecordingProcessRunner()
        let log = InMemoryOperationLog()
        let snapshot = service().snapshot()
        let entry = try #require(snapshot.entries.first { $0.canReset })
        let outcome = try await service(processRunner: runner, log: log).reset(entry, dryRun: true)
        #expect(outcome.dryRun)
        #expect(runner.launches.isEmpty)
        #expect(try log.readAll().first?.dryRun == true)

        let pathClient = try #require(snapshot.entries.first { $0.clientIsPath })
        #expect(!pathClient.canReset)
        await #expect(throws: TCCResetError.self) { try await service().reset(pathClient, dryRun: false) }
    }

    @Test func failedResetSurfacesTheMessage() async throws {
        let runner = RecordingProcessRunner(status: 70, output: "tccutil: No such bundle identifier\n")
        let entry = try #require(service().snapshot().entries.first { $0.scope == .user && $0.canReset })
        await #expect(throws: TCCResetError.failed("tccutil: No such bundle identifier")) {
            try await service(processRunner: runner).reset(entry, dryRun: false)
        }
    }

    @Test func cancelledPasswordPrompt() async throws {
        let entry = try #require(service().snapshot().entries.first { $0.scope == .system && $0.canReset })
        await #expect(throws: TCCResetError.cancelled) {
            try await service(privileged: SimulatedPrivilegedRunner(behaviour: .cancel)).reset(entry, dryRun: false)
        }
    }

    @Test func commandFactoryValidates() throws {
        #expect(throws: PrivilegedCommandError.self) { try PrivilegedCommand.resetPermission(service: "Camera; rm", bundleID: "a.b") }
        #expect(throws: PrivilegedCommandError.self) { try PrivilegedCommand.resetPermission(service: "Camera", bundleID: "-rf") }
        #expect(throws: PrivilegedCommandError.self) { try PrivilegedCommand.resetPermission(service: "Camera", bundleID: "a b") }
        let ok = try PrivilegedCommand.resetPermission(service: "Accessibility", bundleID: "com.raycast.macos")
        #expect(ok.description == "tccutil reset Accessibility com.raycast.macos")
    }
}

@Suite("Privacy: Wi-Fi")
struct WiFiTests {
    @Test func parsesHardwarePorts() {
        let output = "\nHardware Port: Thunderbolt Bridge\nDevice: bridge0\n\nHardware Port: Wi-Fi\nDevice: en0\nEthernet Address: aa\n"
        #expect(WiFiNetworks.wifiDevice(fromHardwarePorts: output) == "en0")
        #expect(WiFiNetworks.wifiDevice(fromHardwarePorts: "Hardware Port: Ethernet\nDevice: en1\n") == nil)
    }

    @Test func parsesPreferredNetworks() {
        let output = "Preferred networks on en0:\n\tHome-5G\n\tDublin Airport Free WiFi\n\t Leading space\n"
        #expect(WiFiNetworks.preferredNetworks(output) == ["Home-5G", "Dublin Airport Free WiFi", " Leading space"])
        #expect(WiFiNetworks.preferredNetworks("en0 is not a Wi-Fi interface.\n") == nil)
        #expect(WiFiNetworks.currentNetwork("Current Wi-Fi Network: eduroam\n") == "eduroam")
        #expect(WiFiNetworks.currentNetwork("You are not associated with an AirPort network.\n") == nil)
    }

    @Test func listingMarksTheCurrentNetwork() async {
        let listing = await WiFiNetworks(processRunner: PrivacyDemo.ProcessRunner(), privileged: SimulatedPrivilegedRunner(), log: nil).listing()
        #expect(listing.device == "en0")
        #expect(listing.networks.count == 6)
        #expect(listing.networks.first { $0.isCurrent }?.ssid == "Home-5G")
    }

    @Test func removalIsOneBatchAndQuoted() async throws {
        let privileged = SimulatedPrivilegedRunner()
        let wifi = WiFiNetworks(processRunner: PrivacyDemo.ProcessRunner(), privileged: privileged, log: nil)
        _ = try await wifi.remove(["Starbucks", "Bob's Wi-Fi"], device: "en0", dryRun: false)
        #expect(privileged.calls.count == 1)
        let lines = privileged.calls[0].commands.map(\.shellLine)
        #expect(lines == ["/usr/sbin/networksetup -removepreferredwirelessnetwork en0 Starbucks",
                          "/usr/sbin/networksetup -removepreferredwirelessnetwork en0 'Bob'\\''s Wi-Fi'"])
    }

    @Test func dryRunRunsNothing() async throws {
        let privileged = SimulatedPrivilegedRunner()
        let outcome = try await WiFiNetworks(processRunner: PrivacyDemo.ProcessRunner(), privileged: privileged, log: nil)
            .remove(["Starbucks"], device: "en0", dryRun: true)
        #expect(outcome.dryRun)
        #expect(privileged.calls.isEmpty)
    }

    @Test func validation() {
        #expect(WiFiNetworks.isValidDevice("en0"))
        #expect(!WiFiNetworks.isValidDevice("en"))
        #expect(!WiFiNetworks.isValidDevice("en0; reboot"))
        #expect(WiFiNetworks.isValidSSID("Café 5G"))
        #expect(!WiFiNetworks.isValidSSID(""))
        #expect(!WiFiNetworks.isValidSSID(String(repeating: "a", count: 33)))
        #expect(!WiFiNetworks.isValidSSID("line\nbreak"))
        #expect(throws: PrivilegedCommandError.self) { try PrivilegedCommand.removePreferredWirelessNetwork(device: "en0", ssid: "") }
    }
}

@Suite("Privacy: recent items")
struct RecentItemsTests {
    @Test func findsGlobalAndPerAppLists() {
        let summary = RecentItemsLocator(fileSystem: demoHome(), reader: PrivacyDemo.Reader()).scan()
        #expect(summary.lists.count == 6)
        #expect(summary.appListCount == 3)
        #expect(summary.totalCount == 20 + 20 + 2 + 30)
        #expect(summary.lists.first?.title == "Recent apps")
    }

    @Test func clearingMovesOnlyTheListsToTrash() async throws {
        let fs = demoHome()
        let summary = RecentItemsLocator(fileSystem: fs, reader: PrivacyDemo.Reader()).scan()
        let remover = SafeRemover(fileSystem: fs, operations: fs, policy: summary.policy(home: fs.homeDirectory.path, exclusions: []), log: nil)
        let report = await remover.remove(RemoveRequest(items: summary.scanItems, modeOverride: .trash, dryRun: false))
        #expect(report.failed.isEmpty)
        #expect(fs.trashed.count == 6)
        #expect(fs.trashed.allSatisfy { $0.hasSuffix(".sfl3") })
    }

    @Test func lockedFolderIsReported() {
        let fs = InMemoryFileSystem(home: "/Users/t")
        fs.addDirectory("/Users/t/Library/Application Support/com.apple.sharedfilelist", readable: false)
        let summary = RecentItemsLocator(fileSystem: fs, reader: NullPrivacyDataReader()).scan()
        #expect(!summary.isAccessible)
    }

    @Test func emptyWhenNothingIsThere() {
        #expect(RecentItemsLocator(fileSystem: InMemoryFileSystem(home: "/Users/t"), reader: NullPrivacyDataReader()).scan().isEmpty)
    }
}
