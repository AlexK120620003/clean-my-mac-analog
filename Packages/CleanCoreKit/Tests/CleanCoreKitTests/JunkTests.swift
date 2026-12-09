import Foundation
import Testing
@testable import CleanCoreKit

// WP1 System Junk: rules, scanner special cases, grouping, names and the removal plan.

private let home = "/Users/alex"

private func junkRules() throws -> [CleanupRule] {
    try JunkRules.bundled(variables: FakeHome.junkVariables)
}

private func scanDemo(running: Set<String> = []) async throws -> (InMemoryFileSystem, ScanResult, [CleanupRule]) {
    let fs = FakeHome.makeWithJunk()
    let rules = try junkRules()
    let result = try await JunkScanner(rules: rules, fileSystem: fs)
        .scanToCompletion(options: ScanOptions(runningBundleIDs: running))
    return (fs, result, rules)
}

@Suite("Junk rules")
struct JunkRuleTests {
    @Test func placeholdersAreResolved() {
        #expect(JunkRules.resolve(pattern: "$TMPDIR/*", variables: ["TMPDIR": "/private/var/folders/ab/cd/T/"]) == "/private/var/folders/ab/cd/T/*")
        #expect(JunkRules.resolve(pattern: "~/Library/Caches/*", variables: [:]) == "~/Library/Caches/*")
    }

    @Test func unresolvableOrShallowPlaceholdersAreDropped() {
        #expect(JunkRules.resolve(pattern: "$TMPDIR/*", variables: [:]) == nil)
        #expect(JunkRules.resolve(pattern: "$TMPDIR/*", variables: ["TMPDIR": "/tmp"]) == nil)
        #expect(JunkRules.resolve(pattern: "$TMPDIR/*", variables: ["TMPDIR": "/"]) == nil)
        #expect(JunkRules.resolve(pattern: "$TMPDIR/*", variables: ["TMPDIR": "relative/T"]) == nil)

        let rule = CleanupRule(id: "t", title: "T", paths: ["$TMPDIR/*"], risk: .review, mode: .trash, reason: "")
        #expect(JunkRules.resolve([rule], variables: [:]).isEmpty)
        #expect(JunkRules.resolve([rule], variables: FakeHome.junkVariables).first?.paths == [FakeHome.demoTempDirectory + "/*"])
    }

    @Test func bundledRulesCoverTheWorkPackage() throws {
        let ids = Set(try junkRules().map(\.id))
        for expected in ["user-caches", "user-logs", "crash-reports", "temp-files", "user-trash", "ios-backups",
                         "xcode-derived-data", "xcode-archives", "xcode-device-support", "xcode-simulator-caches",
                         "xcode-simulator-devices",
                         "npm-cache", "yarn-cache", "pnpm-store", "homebrew-cache", "pip-cache", "cargo-registry-cache",
                         "gradle-cache", "system-caches", "system-logs"] {
            #expect(ids.contains(expected), "missing rule \(expected)")
        }
    }

    @Test func everyRuleIsWellFormed() throws {
        for rule in try junkRules() {
            #expect(rule.module == .junk)
            #expect(!rule.reason.isEmpty, "\(rule.id) has no reason")
            #expect(rule.symbol != nil, "\(rule.id) has no symbol")
            // Permanent deletion only for things that rebuild themselves or are already in the Trash.
            if rule.mode == .delete {
                #expect(rule.risk == .safe || ["user-trash", "gradle-cache", SimulatorDeviceInfo.ruleID].contains(rule.id),
                        "\(rule.id) deletes but is \(rule.risk)")
            }
            // System-wide locations need admin, user ones must not.
            let systemWide = rule.paths.allSatisfy { $0.hasPrefix("/") && !$0.hasPrefix(FakeHome.demoTempDirectory) }
            #expect(rule.needsAdmin == systemWide, "\(rule.id) admin flag does not match its paths")
        }
    }

    /// A rule the remover would always refuse is a bug: the user would see items they cannot clean.
    @Test func everyRulePathIsRemovableUnderItsOwnPolicy() throws {
        let rules = try junkRules()
        let policy = SafetyPolicy.forRules(rules, home: home)
        for rule in rules {
            for pattern in rule.paths {
                let expanded = SafetyPolicy.expand(pattern, home: home)
                let sample = Glob.hasWildcard(expanded)
                    ? SafetyPolicy.fixedPrefix(of: expanded) + "/sample.item"
                    : expanded
                let verdict = policy.check(URL(fileURLWithPath: sample), mode: rule.mode)
                #expect(verdict.isAllowed, "\(rule.id): \(sample) is blocked: \(verdict)")
            }
        }
    }

    @Test func rulesNeverReachUserContent() throws {
        let policy = SafetyPolicy.forRules(try junkRules(), home: home)
        for path in ["/Users/alex/Documents/a.docx", "/Users/alex/Library/Mail/V10/x", "/Users/alex/Library/Caches",
                     "/Users/alex/.Trash", "/Library/Caches", "/System/Library/Caches/x", "/private/var/db/x"] {
            #expect(!policy.check(URL(fileURLWithPath: path), mode: .trash).isAllowed, "\(path) must be blocked")
        }
    }
}

@Suite("Junk scanner")
struct JunkScannerTests {
    @Test func findsEveryCategoryInTheDemoHome() async throws {
        let (_, result, _) = try await scanDemo()
        let byPath = Dictionary(result.items.map { ($0.url.path, $0) }, uniquingKeysWith: { first, _ in first })
        func category(_ path: String) -> String? { byPath[path]?.categoryID }

        #expect(category("\(home)/Library/Caches/com.spotify.client") == "user-caches")
        #expect(category("\(home)/Library/Logs/JetBrains") == "user-logs")
        #expect(category("\(home)/Library/Logs/DiagnosticReports/Xcode-2026-11-02.ips") == "crash-reports")
        #expect(category("\(FakeHome.demoTempDirectory)/node-compile-cache-v22.bin") == "temp-files")
        #expect(category("\(home)/Library/Developer/CoreSimulator/Caches/dyld") == "xcode-simulator-caches")
        #expect(category("\(home)/Library/Developer/Xcode/UserData/Previews/Simulator Devices") == "xcode-previews")
        #expect(category("\(home)/Library/Caches/Yarn") == "yarn-cache")
        #expect(category("\(home)/Library/Caches/CocoaPods") == "cocoapods-cache")
        #expect(category("\(home)/Library/Caches/org.swift.swiftpm") == "swiftpm-cache")
        #expect(category("\(home)/.gradle/caches") == "gradle-cache")
        #expect(category("\(home)/.bun/install/cache") == "bun-cache")
        #expect(category("\(home)/Library/iTunes/iPhone Software Updates/iPhone16,1_18.2_22C152_Restore.ipsw") == "ios-software-updates")
        #expect(category("/Library/Caches/com.vendor.updater") == "system-caches")
        #expect(category("/private/var/log/system.log.3.gz") == "system-logs")
        #expect(category("\(home)/.Trash/old-installer.dmg") == "user-trash")
    }

    @Test func leavesFreshTempFilesAppleCachesAndLiveLogsAlone() async throws {
        let (_, result, _) = try await scanDemo()
        let paths = Set(result.items.map(\.url.path))
        #expect(!paths.contains("\(FakeHome.demoTempDirectory)/fresh-download.part"))
        #expect(!paths.contains("\(FakeHome.demoTempDirectory)/com.apple.dt.Xcode.pbxbuild"))
        #expect(!paths.contains("/Library/Caches/com.apple.iconservices.store"))
        #expect(!paths.contains("/private/var/log/system.log"))
        #expect(!paths.contains { $0.contains("/Documents/") || $0.contains("/Movies/") })
        #expect(paths.count == result.items.count, "a path was reported twice")
    }

    @Test func simulatorsAreOfferedForReviewAndNeverWhileSimulatorRuns() async throws {
        let (_, result, _) = try await scanDemo()
        let simulators = result.items.filter { $0.categoryID == SimulatorDeviceInfo.ruleID }
        #expect(simulators.map(\.url.path) == [FakeHome.demoSimulatorFolder()])
        let simulator = try #require(simulators.first)
        #expect(simulator.risk == .review && !simulator.selectedByDefault)
        #expect(simulator.mode == .delete && simulator.isDirectory && !simulator.requiresAdmin)
        // CoreSimulator's own index of the folder is not a simulator.
        #expect(!result.items.contains { $0.url.lastPathComponent == "device_set.plist" })

        // simctl is safe to use next to Xcode, but not under a simulator that is on screen.
        let (_, withXcode, _) = try await scanDemo(running: ["com.apple.dt.Xcode"])
        #expect(withXcode.items.contains { $0.categoryID == SimulatorDeviceInfo.ruleID })
        let (_, withSimulator, _) = try await scanDemo(running: ["com.apple.iphonesimulator"])
        #expect(!withSimulator.items.contains { $0.categoryID == SimulatorDeviceInfo.ruleID })
    }

    @Test func systemItemsNeedAdminAndAreNotPreselected() async throws {
        let (_, result, _) = try await scanDemo()
        let system = result.items.filter { $0.categoryID.hasPrefix("system-") }
        #expect(!system.isEmpty)
        #expect(system.allSatisfy { $0.requiresAdmin && !$0.selectedByDefault })
        #expect(result.items.filter { !$0.categoryID.hasPrefix("system-") }.allSatisfy { !$0.requiresAdmin })
    }

    @Test func cachesOfRunningAppsAreSkipped() async throws {
        let (_, idle, _) = try await scanDemo()
        #expect(idle.items.contains { $0.url.lastPathComponent == "com.example.running" })
        let (_, busy, _) = try await scanDemo(running: ["com.example.running"])
        #expect(!busy.items.contains { $0.url.lastPathComponent == "com.example.running" })
    }

    @Test func runningXcodeSkipsItsRules() async throws {
        let (_, result, _) = try await scanDemo(running: ["com.apple.dt.Xcode"])
        let categories = Set(result.items.map(\.categoryID))
        #expect(!categories.contains("xcode-derived-data"))
        #expect(!categories.contains("xcode-simulator-caches"))
        #expect(!categories.contains("xcode-previews"))
        #expect(categories.contains("xcode-archives"))
    }
}

@Suite("Junk catalog")
struct JunkCatalogTests {
    @Test func groupsFollowRuleOrderAndCarryTheHighestRisk() async throws {
        let (_, result, rules) = try await scanDemo()
        let groups = JunkCatalog.group(result.items, rules: rules)
        #expect(Array(groups.map(\.id).prefix(4)) == ["User Caches", "Logs", "Temporary Files", "Xcode"])
        #expect(groups.last?.id == "Trash Bins")

        let xcode = try #require(groups.first { $0.id == "Xcode" })
        #expect(xcode.risk == .caution) // archives are in there
        #expect(xcode.reason == JunkCatalog.groupSummaries["Xcode"])
        #expect(xcode.items.map(\.sizeBytes) == xcode.items.map(\.sizeBytes).sorted(by: >))

        let logs = try #require(groups.first { $0.id == "Logs" })
        #expect(Set(logs.items.map(\.categoryID)) == ["user-logs", "crash-reports"])

        let system = try #require(groups.first { $0.id == "System Caches & Logs" })
        #expect(system.requiresAdmin)
        #expect(!(groups.first { $0.id == "User Caches" }?.requiresAdmin ?? true))

        #expect(groups.reduce(0) { $0 + $1.items.count } == result.items.count)
    }

    @Test func displayNames() throws {
        let rules = try junkRules()
        func rule(_ id: String) -> CleanupRule? { rules.first { $0.id == id } }
        func item(_ path: String, _ category: String) -> ScanItem {
            ScanItem(url: URL(fileURLWithPath: path), sizeBytes: 1, isDirectory: true, moduleID: .junk, categoryID: category, risk: .safe, reason: "")
        }

        let derived = item("\(home)/Library/Developer/Xcode/DerivedData/CleanAnalog-gfhdkqzbxaplmnbvcxzlkjhgfdsa", "xcode-derived-data")
        #expect(JunkCatalog.displayName(for: derived, rule: rule("xcode-derived-data")) == "CleanAnalog")

        let npm = item("\(home)/.npm/_cacache", "npm-cache")
        #expect(JunkCatalog.displayName(for: npm, rule: rule("npm-cache")) == "npm cache")

        let berry = item("\(home)/.yarn/berry/cache", "yarn-cache")
        #expect(JunkCatalog.displayName(for: berry, rule: rule("yarn-cache")) == "Yarn cache (berry/cache)")

        let spotify = item("\(home)/Library/Caches/com.spotify.client", "user-caches")
        #expect(JunkCatalog.displayName(for: spotify, rule: rule("user-caches")) == "com.spotify.client")

        let backup = item(FakeHome.demoBackupFolder(), "ios-backups")
        let info = FakeHome.demoJunkDetails().backupInfo(at: backup.url)
        #expect(JunkCatalog.displayName(for: backup, rule: rule("ios-backups"), backup: info) == "Alex's iPhone (iOS 18.2)")
        #expect(JunkCatalog.displayName(for: backup, rule: rule("ios-backups")) == "00008110-001A")

        let simulator = item(FakeHome.demoSimulatorFolder(), SimulatorDeviceInfo.ruleID)
        let device = FakeHome.demoJunkDetails().simulatorInfo(at: simulator.url)
        #expect(JunkCatalog.displayName(for: simulator, rule: rule(SimulatorDeviceInfo.ruleID), simulator: device) == "iPhone 16 Pro (iOS 18.2)")
        #expect(JunkCatalog.displayName(for: simulator, rule: rule(SimulatorDeviceInfo.ruleID)) == "5E2A7C1B-9D40-4F6E-8A13-0C2B7D9E4F51")
    }

    @Test func derivedDataHashStripping() {
        #expect(JunkCatalog.stripDerivedDataHash("my-app-abcdefghijklmnop") == "my-app")
        #expect(JunkCatalog.stripDerivedDataHash("Foo-Bar") == "Foo-Bar")
        #expect(JunkCatalog.stripDerivedDataHash("Tool-abc") == "Tool-abc")
        #expect(JunkCatalog.stripDerivedDataHash("NoDash") == "NoDash")
        #expect(JunkCatalog.stripDerivedDataHash("-abcdefghijkl") == "-abcdefghijkl")
    }

    @Test func skippedLocationsAreNamed() async throws {
        let fs = FakeHome.makeWithJunk()
        fs.addDirectory("\(home)/.Trash", readable: false)
        fs.addDirectory("\(home)/Library/Application Support/MobileSync/Backup", readable: false)
        let rules = try junkRules()
        let result = try await JunkScanner(rules: rules, fileSystem: fs).scanToCompletion()
        let titles = JunkCatalog.inaccessibleTitles(result.inaccessible, rules: rules, home: home)
        #expect(titles == ["iOS Backups", "Trash"])
        #expect(JunkCatalog.skippedSentence(titles) == "iOS Backups and Trash were skipped.")
        #expect(JunkCatalog.skippedSentence(["Trash"]) == "Trash was skipped.")
        #expect(JunkCatalog.skippedSentence(["A", "B", "C"]) == "A, B and 1 other location were skipped.")
        #expect(JunkCatalog.skippedSentence(["A", "B", "C", "D"]) == "A, B and 2 other locations were skipped.")
        #expect(JunkCatalog.skippedSentence([]) == nil)
    }
}

@Suite("iOS backup info")
struct IOSBackupInfoTests {
    func plist(_ body: String) -> Data {
        Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>\(body)</dict></plist>
        """.utf8)
    }

    @Test func parsesDeviceNameModelAndVersion() throws {
        let info = try #require(IOSBackupInfo(plistData: plist("""
            <key>Device Name</key><string>Alex's iPhone</string>
            <key>Product Type</key><string>iPhone16,1</string>
            <key>Product Version</key><string>18.2</string>
            <key>Last Backup Date</key><date>2026-08-14T09:30:00Z</date>
            """)))
        #expect(info.deviceName == "Alex's iPhone")
        #expect(info.productType == "iPhone16,1")
        #expect(info.title == "Alex's iPhone (iOS 18.2)")
        #expect(info.lastBackupDate == Date(timeIntervalSince1970: 1_786_699_800))
    }

    @Test func fallsBackToDisplayNameAndNamesIPadOS() throws {
        let info = try #require(IOSBackupInfo(plistData: plist("""
            <key>Display Name</key><string>Work iPad</string>
            <key>Product Type</key><string>iPad14,3</string>
            <key>Product Version</key><string>17.5</string>
            """)))
        #expect(info.title == "Work iPad (iPadOS 17.5)")
    }

    @Test func rejectsGarbageAndNamelessPlists() {
        #expect(IOSBackupInfo(plistData: Data("not a plist".utf8)) == nil)
        #expect(IOSBackupInfo(plistData: plist("<key>Product Type</key><string>iPhone16,1</string>")) == nil)
        #expect(IOSBackupInfo(deviceName: "Phone").title == "Phone")
    }
}

@Suite("Simulator device info")
struct SimulatorDeviceInfoTests {
    func plist(_ body: String) -> Data {
        Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>\(body)</dict></plist>
        """.utf8)
    }

    @Test func parsesNameRuntimeAndState() throws {
        let info = try #require(SimulatorDeviceInfo(plistData: plist("""
            <key>UDID</key><string>5E2A7C1B-9D40-4F6E-8A13-0C2B7D9E4F51</string>
            <key>name</key><string>iPhone 16 Pro</string>
            <key>runtime</key><string>com.apple.CoreSimulator.SimRuntime.iOS-18-2</string>
            <key>state</key><integer>1</integer>
            <key>lastBootedAt</key><date>2026-08-14T09:30:00Z</date>
            """)))
        #expect(info.name == "iPhone 16 Pro")
        #expect(info.runtimeName == "iOS 18.2")
        #expect(!info.isBooted)
        #expect(info.title == "iPhone 16 Pro (iOS 18.2)")
        #expect(info.lastBooted == Date(timeIntervalSince1970: 1_786_699_800))
    }

    @Test func marksBootedSimulators() throws {
        let info = try #require(SimulatorDeviceInfo(plistData: plist("""
            <key>name</key><string>Apple Vision Pro</string>
            <key>runtime</key><string>com.apple.CoreSimulator.SimRuntime.xrOS-2-0</string>
            <key>state</key><integer>3</integer>
            """)))
        #expect(info.isBooted)
        #expect(info.title == "Apple Vision Pro (visionOS 2.0), booted")
    }

    @Test func survivesOddRuntimesAndRejectsGarbage() {
        #expect(SimulatorDeviceInfo(name: "iPad", runtime: "com.apple.CoreSimulator.SimRuntime.iOS-17-0-1").title == "iPad (iOS 17.0.1)")
        #expect(SimulatorDeviceInfo(name: "iPad", runtime: "something else").title == "iPad")
        #expect(SimulatorDeviceInfo(name: "iPad").title == "iPad")
        #expect(SimulatorDeviceInfo(plistData: Data("not a plist".utf8)) == nil)
        #expect(SimulatorDeviceInfo(plistData: plist("<key>runtime</key><string>x</string>")) == nil)
    }
}

/// Records what it was asked to delete and removes the folder like simctl would.
final class RecordingSimulatorControl: SimulatorControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var udids: [String] = []
    let fileSystem: InMemoryFileSystem
    let failure: String?

    init(fileSystem: InMemoryFileSystem, failure: String? = nil) {
        self.fileSystem = fileSystem
        self.failure = failure
    }

    var deleted: [String] {
        lock.lock(); defer { lock.unlock() }
        return udids
    }

    func delete(udid: String) async -> String? {
        if let failure { return failure }
        record(udid)
        return await FolderSimulatorControl(operations: fileSystem, home: home).delete(udid: udid)
    }

    private func record(_ udid: String) {
        lock.lock(); defer { lock.unlock() }
        udids.append(udid)
    }
}

@Suite("Simulator remover")
struct SimulatorRemoverTests {
    let udid = "5E2A7C1B-9D40-4F6E-8A13-0C2B7D9E4F51"

    func setUp(failure: String? = nil) async throws -> (InMemoryFileSystem, ScanItem, RecordingSimulatorControl, SimulatorRemover, InMemoryOperationLog) {
        let (fs, result, rules) = try await scanDemo()
        let simulator = try #require(result.items.first { $0.categoryID == SimulatorDeviceInfo.ruleID })
        let control = RecordingSimulatorControl(fileSystem: fs, failure: failure)
        let log = InMemoryOperationLog()
        let remover = SimulatorRemover(control: control, fileSystem: fs, policy: .forRules(rules, home: home), log: log)
        return (fs, simulator, control, remover, log)
    }

    @Test func recognisesOnlyDeviceFolders() {
        let devices = SimulatorRemover.devicesFolder(home: home)
        func parse(_ path: String) -> String? { SimulatorRemover.udid(of: URL(fileURLWithPath: path), home: home) }
        #expect(parse("\(devices)/\(udid)") == udid)
        #expect(parse("\(devices)/\(udid)/") == udid)
        #expect(parse("\(devices)/device_set.plist") == nil)
        #expect(parse("\(devices)/\(udid)/data") == nil)
        #expect(parse(devices) == nil)
        #expect(parse("\(home)/Documents/\(udid)") == nil)
    }

    @Test func deletesThroughTheControlAndLogs() async throws {
        let (fs, simulator, control, remover, log) = try await setUp()

        let rehearsal = await remover.remove([simulator], dryRun: true)
        #expect(rehearsal.dryRun && rehearsal.succeeded == [simulator.id])
        #expect(control.deleted.isEmpty && fs.exists(simulator.url))

        let report = await remover.remove([simulator], dryRun: false)
        #expect(report.succeeded == [simulator.id] && report.failed.isEmpty)
        #expect(report.mode == .delete && !report.canUndo)
        #expect(report.freedBytes == simulator.sizeBytes)
        #expect(control.deleted == [udid])
        #expect(!fs.exists(simulator.url))
        let records = try log.readAll()
        #expect(records.count == 2)
        #expect(records.last?.mode == .delete && records.last?.paths == [simulator.url.path])
    }

    @Test func reportsWhatSimctlSaidAndRefusesOtherPaths() async throws {
        let (fs, simulator, control, remover, _) = try await setUp(failure: "Invalid device: \(udid)")
        let report = await remover.remove([simulator], dryRun: false)
        #expect(report.succeeded.isEmpty)
        #expect(report.failed.first?.message == "Invalid device: \(udid)")
        #expect(fs.exists(simulator.url))

        let stranger = ScanItem(url: URL(fileURLWithPath: "\(home)/Library/Caches/com.spotify.client"), sizeBytes: 1, isDirectory: true,
                                moduleID: .junk, categoryID: SimulatorDeviceInfo.ruleID, risk: .review, reason: "")
        let refused = await remover.remove([stranger], dryRun: false)
        #expect(refused.failed.first?.message == "Not a simulator folder")
        #expect(control.deleted.isEmpty && fs.exists(stranger.url))
    }

    @Test func simctlFailuresBecomeMessages() async {
        struct Runner: ProcessRunning {
            let result: ProcessResult
            func run(_ executable: String, _ arguments: [String]) async throws -> ProcessResult {
                #expect(executable == "/usr/bin/xcrun" && arguments == ["simctl", "delete", "ABC"])
                return result
            }
        }
        let fine = await SimctlSimulatorControl(runner: Runner(result: ProcessResult(status: 0, output: ""))).delete(udid: "ABC")
        #expect(fine == nil)
        let invalid = await SimctlSimulatorControl(runner: Runner(result: ProcessResult(status: 148, output: "Invalid device: ABC\n"))).delete(udid: "ABC")
        #expect(invalid == "Invalid device: ABC")
        let silent = await SimctlSimulatorControl(runner: Runner(result: ProcessResult(status: 1, output: ""))).delete(udid: "ABC")
        #expect(silent == "simctl exited with status 1")
    }
}

@Suite("Junk removal plan")
struct JunkRemovalPlanTests {
    @Test func simulatorsNeverReachSafeRemover() async throws {
        let (fs, result, rules) = try await scanDemo()
        let simulator = try #require(result.items.first { $0.categoryID == SimulatorDeviceInfo.ruleID })
        let cache = try #require(result.items.first { $0.categoryID == "user-caches" })
        let requests = JunkRemovalPlan.requests(for: [cache, simulator], preferTrash: true, dryRun: false)
        #expect(requests.flatMap(\.items) == [cache])
        #expect(JunkRemovalPlan.effectiveMode(of: simulator, preferTrash: true) == .delete)
        #expect(JunkRemovalPlan.deletesPermanently([simulator], preferTrash: true))

        let safeRemover = SafeRemover(fileSystem: fs, operations: fs, policy: .forRules(rules, home: home), log: nil)
        // Without a simulator remover the simulator is reported, not touched.
        let without = await JunkRemovalPlan.run([simulator], preferTrash: true, dryRun: false, remover: safeRemover)
        #expect(without.succeeded.isEmpty && without.failed.map(\.itemID) == [simulator.id])
        #expect(fs.exists(simulator.url) && fs.trashed.isEmpty && fs.deleted.isEmpty)

        let control = RecordingSimulatorControl(fileSystem: fs)
        let simulators = SimulatorRemover(control: control, fileSystem: fs, policy: .forRules(rules, home: home), log: nil)
        let report = await JunkRemovalPlan.run([cache, simulator], preferTrash: true, dryRun: false, remover: safeRemover, simulators: simulators)
        #expect(Set(report.succeeded) == [cache.id, simulator.id] && report.failed.isEmpty)
        #expect(fs.trashed == [cache.url.path])
        #expect(control.deleted == [simulator.url.lastPathComponent])
        #expect(report.mode == .trash) // mixed: the cache went to the Trash
        #expect(report.trashed.map(\.itemID) == [cache.id])
    }

    @Test func scanTimeReachesEveryRequest() async throws {
        let (_, result, _) = try await scanDemo()
        let trashItem = try #require(result.items.first { $0.categoryID == "user-trash" })
        let cache = try #require(result.items.first { $0.categoryID == "user-caches" })
        let requests = JunkRemovalPlan.requests(for: [cache, trashItem], preferTrash: true, dryRun: true, scannedAt: result.startedAt)
        #expect(requests.count == 2)
        #expect(requests.allSatisfy { $0.unchangedSince == result.startedAt })
        #expect(JunkRemovalPlan.requests(for: [cache], preferTrash: true, dryRun: true).allSatisfy { $0.unchangedSince == nil })
    }

    @Test func trashContentsAreAlwaysDeleted() async throws {
        let (_, result, _) = try await scanDemo()
        let trashItem = try #require(result.items.first { $0.categoryID == "user-trash" })
        let cache = try #require(result.items.first { $0.categoryID == "user-caches" })

        let requests = JunkRemovalPlan.requests(for: [cache, trashItem], preferTrash: true, dryRun: true)
        #expect(requests.count == 2)
        #expect(requests[0].modeOverride == .trash && requests[0].items == [cache])
        #expect(requests[1].modeOverride == nil && requests[1].items == [trashItem])

        #expect(JunkRemovalPlan.effectiveMode(of: trashItem, preferTrash: true) == .delete)
        #expect(JunkRemovalPlan.effectiveMode(of: cache, preferTrash: true) == .trash)
        #expect(!JunkRemovalPlan.deletesPermanently([cache], preferTrash: true))
        #expect(JunkRemovalPlan.deletesPermanently([cache, trashItem], preferTrash: true))
        #expect(JunkRemovalPlan.requests(for: [], preferTrash: true, dryRun: true).isEmpty)
    }

    @Test func runRemovesThroughSafeRemover() async throws {
        let (fs, result, rules) = try await scanDemo()
        let log = InMemoryOperationLog()
        let remover = SafeRemover(fileSystem: fs, operations: fs, policy: .forRules(rules, home: home), log: log)
        let picked = result.items.filter { ["user-trash", "user-caches", "system-caches"].contains($0.categoryID) }
        let admin = picked.filter(\.requiresAdmin)
        #expect(!admin.isEmpty)

        let report = await JunkRemovalPlan.run(picked, preferTrash: true, dryRun: false, remover: remover)
        #expect(report.failed.isEmpty)
        #expect(Set(report.skippedNeedsAdmin) == Set(admin.map(\.id)))
        #expect(report.succeeded.count == picked.count - admin.count)
        #expect(fs.deleted == ["\(home)/.Trash/old-installer.dmg"])
        #expect(fs.trashed.count == picked.filter { $0.categoryID == "user-caches" }.count)
        #expect(report.mode == .trash) // mixed: something went to the Trash
        #expect(report.canUndo)
        #expect(admin.allSatisfy { fs.exists($0.url) })
        #expect(try log.readAll().count == 2)
    }

    @Test func dryRunTouchesNothing() async throws {
        let (fs, result, rules) = try await scanDemo()
        let remover = SafeRemover(fileSystem: fs, operations: fs, policy: .forRules(rules, home: home), log: nil)
        let simulators = SimulatorRemover(control: FolderSimulatorControl(operations: fs, home: home), fileSystem: fs,
                                          policy: .forRules(rules, home: home), log: nil)
        let report = await JunkRemovalPlan.run(result.items, preferTrash: true, dryRun: true, remover: remover, simulators: simulators)
        #expect(report.dryRun)
        #expect(fs.trashed.isEmpty && fs.deleted.isEmpty)
        #expect(report.freedBytesMeasured == nil)
        #expect(report.succeeded.count + report.skippedNeedsAdmin.count == result.items.count)
    }

    @Test func mergeReportsDeleteOnlyWhenEverythingWasDeleted() {
        let deleted = RemoveReport(freedBytesEstimated: 10, freedBytesMeasured: 10, succeeded: ["a"], failed: [],
                                   skippedNeedsAdmin: [], dryRun: false, mode: .delete)
        let trashed = RemoveReport(freedBytesEstimated: 5, freedBytesMeasured: 0, succeeded: ["b"], failed: [],
                                   skippedNeedsAdmin: ["c"], dryRun: false, mode: .trash)
        let both = JunkRemovalPlan.merge([trashed, deleted], dryRun: false)
        #expect(both.mode == .trash)
        #expect(both.freedBytesEstimated == 15)
        // Mixed Trash + delete: the volume delta covers only part of it, so no measured total.
        #expect(both.freedBytesMeasured == nil)
        #expect(both.freedBytes == 15)
        #expect(JunkRemovalPlan.merge([deleted], dryRun: false).freedBytesMeasured == 10)
        #expect(both.succeeded == ["b", "a"])
        #expect(both.skippedNeedsAdmin == ["c"])
        #expect(JunkRemovalPlan.merge([deleted], dryRun: false).mode == .delete)
        #expect(JunkRemovalPlan.merge([], dryRun: true).freedBytesMeasured == nil)
    }
}
