import CleanCoreKit
import CleanMacKit
import Foundation

// cleanctl: the same scan/review/remove pipeline as the app, from the terminal.
// Dry run by default. `--execute` moves items to the Trash through SafeRemover.

let usage = """
usage: cleanctl <command> [options]

commands:
  rules                     List the bundled cleanup rules
  scan [--demo] [--json]    Scan for junk and print what was found
  clean [--demo] [--all] [--category <id>] [--execute]
                            Remove Safe items (or --all) via SafeRemover.
                            Dry run unless --execute; --execute uses the Trash
                            (Trash contents themselves are deleted permanently).
  history [--limit N]       Show the operation log
  diskmap [path] [--posix] [--depth N]
                            Walk a folder (default: home) like Space Map and print the biggest
                            folders with timings. --posix uses readdir instead of getattrlistbulk.
  large [--min MB]          List Large & Old Files candidates in your home folder
  downloads [--demo]        Downloads with their source, installers matched to apps, Mail attachments
  ai [--demo]               Models, caches, logs and chats of AI tools (Ollama, Hugging Face, Claude...). Read-only.
  dupes [path] [--min KB]   Find identical files (default: home, 100 KB+). Read-only.
  similar [path] [--level strict|balanced|loose]
                            Group photos that look alike with Vision. Read-only.
  apps [--demo] [--leftovers <name>]
                            List installed apps by size (app + data). With --leftovers,
                            show the leftovers the Uninstaller finds for that app. Read-only.
  privacy [--demo]          Browsers (per profile and kind), recent items, saved Wi-Fi networks
                            and app permissions (TCC), as the Privacy screen sees them. Read-only.
  permissions [--demo]      App permissions (TCC) grouped by app, as the App Permissions screen
                            shows them; flags apps that are no longer installed. Read-only.
  updates [--demo] [--no-brew-update]
                            Check Sparkle feeds, Homebrew casks and the App Store for newer
                            versions of installed apps. Read-only (never installs anything).
  leftovers [--demo]        List data in ~/Library from apps that are no longer installed. Read-only.
  browsers [--tabs]         Installed browsers, their processes and memory, extensions. --tabs also
                            reads open tabs of running browsers (asks for Automation). Read-only.
  cloud [--demo]            Cloud folders (iCloud Drive, ~/Library/CloudStorage): downloaded versus
                            cloud-only, largest downloaded files. Read-only, downloads nothing.
  security [--demo]         Protection status (SIP, Gatekeeper, FileVault, Firewall, XProtect, updates)
                            and system extensions, profiles and cron jobs. Read-only.

options:
  --demo    Use the fake home folder from the fixtures instead of your real one
"""

var args = Array(CommandLine.arguments.dropFirst())
@MainActor func flag(_ name: String) -> Bool {
    if let i = args.firstIndex(of: name) { args.remove(at: i); return true }
    return false
}
@MainActor func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let value = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return value
}

guard let command = args.first else {
    print(usage)
    exit(1)
}
args.removeFirst()

let demo = flag("--demo")
let rules: [CleanupRule]
do {
    let bundled = try JunkRules.bundled(variables: demo ? FakeHome.junkVariables : JunkRules.liveVariables())
    rules = demo ? bundled : JunkRules.withVolumeTrashes(bundled, trashFolders: MacVolumeTrashes.current())
} catch {
    FileHandle.standardError.write(Data("Could not load rules: \(error)\n".utf8))
    exit(2)
}

let home = FileManager.default.homeDirectoryForCurrentUser
let fileSystem: FileSystem
let operations: FileOperations
var demoHome: InMemoryFileSystem?
if demo {
    let fake = FakeHome.makeWithJunk()
    demoHome = fake
    fileSystem = fake
    operations = fake
} else {
    fileSystem = MacFileSystem(homeDirectory: home)
    operations = MacFileOperations()
}
let log: OperationLogging = demo ? InMemoryOperationLog() : JSONLOperationLog(fileURL: JSONLOperationLog.defaultURL(home: home))

func pad(_ s: String, _ n: Int) -> String { s.count >= n ? s : s + String(repeating: " ", count: n - s.count) }
func lpad(_ s: String, _ n: Int) -> String { s.count >= n ? s : String(repeating: " ", count: n - s.count) + s }

@MainActor func scan() async throws -> ScanResult {
    let running = await MainActor.run { RunningApps.bundleIdentifiers() }
    return try await JunkScanner(rules: rules, fileSystem: fileSystem).scanToCompletion(options: ScanOptions(runningBundleIDs: running))
}

switch command {
case "rules":
    for rule in rules {
        print("\(pad(rule.id, 24)) \(pad(rule.risk.rawValue, 8)) \(pad(rule.mode.rawValue, 7)) \(rule.paths.joined(separator: ", "))")
    }

case "scan":
    let json = flag("--json")
    let result = try await scan()
    if json {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        print(String(data: try encoder.encode(result.items), encoding: .utf8) ?? "[]")
    } else {
        let homePath = fileSystem.homeDirectory.path
        let details: JunkDetailsProvider = demo ? FakeHome.demoJunkDetails() : MacJunkDetails()
        for item in result.items {
            // Simulator folders are named by UDID: show what Xcode calls them.
            let simulator = item.categoryID == SimulatorDeviceInfo.ruleID ? details.simulatorInfo(at: item.url) : nil
            let name = simulator.map { "  [\($0.title)]" } ?? ""
            print("\(pad(item.risk.rawValue, 8)) \(lpad(ByteFormat.string(item.sizeBytes), 9))  \(pad(item.categoryID, 22)) \(PathFormat.abbreviated(item.url.path, home: homePath))\(name)")
        }
        let safe = result.items.filter { $0.risk == .safe }.reduce(0) { $0 + $1.sizeBytes }
        print("\n\(CountFormat.items(result.items.count)), \(ByteFormat.about(result.totalBytes)) in total, \(ByteFormat.string(safe)) Safe.")
        if !result.inaccessible.isEmpty {
            print("Skipped \(result.inaccessible.count) locations without permission (grant Full Disk Access to your terminal to include them).")
        }
    }

case "clean":
    let execute = flag("--execute")
    let all = flag("--all")
    let category = option("--category")
    let result = try await scan()
    let items = result.items.filter { (all || $0.risk == .safe) && (category == nil || $0.categoryID == category) }
    let remover = SafeRemover(fileSystem: fileSystem, operations: operations,
                              policy: .forRules(rules, home: fileSystem.homeDirectory.path), log: log)
    let homePath = fileSystem.homeDirectory.path
    let control: SimulatorControlling = demo ? FolderSimulatorControl(operations: operations, home: homePath) : SimctlSimulatorControl()
    let simulators = SimulatorRemover(control: control, fileSystem: fileSystem, policy: .forRules(rules, home: homePath), log: log)
    let report = await JunkRemovalPlan.run(items, preferTrash: true, dryRun: !execute, remover: remover, simulators: simulators)
    print("\(report.dryRun ? "Dry run: would remove" : "Removed") \(CountFormat.items(report.succeeded.count)), \(ByteFormat.about(report.freedBytesEstimated)).")
    for failure in report.failed { print("  failed: \(failure.path): \(failure.message)") }
    if !report.skippedNeedsAdmin.isEmpty { print("  skipped \(report.skippedNeedsAdmin.count) items that need admin rights") }
    if report.dryRun { print("Nothing changed. Add --execute to remove these items (to the Trash, except Trash contents and simulators).") }

case "history":
    let limit = Int(option("--limit") ?? "20") ?? 20
    let records = (try? log.readAll()) ?? []
    for r in records.suffix(limit).reversed() {
        let when = r.date.formatted(date: .abbreviated, time: .shortened)
        print("\(pad(when, 22)) \(pad(r.module.rawValue, 12)) \(r.dryRun ? "dry-run" : r.mode.rawValue) \(lpad("\(r.succeededCount)", 6)) items \(lpad(ByteFormat.string(OperationHistory.freedBytes(r)), 9))")
    }
    if records.isEmpty { print("No operations logged yet.") }

case "diskmap":
    let posix = flag("--posix")
    let depth = Int(option("--depth") ?? "2") ?? 2
    let services = demo ? DiskServices.inMemory(fileSystem) : MacDiskServices.live(home: home)
    let root = args.first.map { ($0 as NSString).expandingTildeInPath } ?? fileSystem.homeDirectory.path
    let reader: DirectoryReader = posix && !demo ? PosixDirectoryReader() : services.reader
    let started = Date()
    let summary = try await DiskWalker(reader: reader, options: services.walkOptions(root)).walk(root)
    let tree = DiskTree(summary: summary)
    func printLevel(_ index: Int, _ level: Int) {
        for child in tree.children(of: index).prefix(level == 0 ? 15 : 5) {
            let node = tree[child]
            let indent = String(repeating: "  ", count: level)
            let mark = node.kind == .noAccess ? " (no access)" : node.kind == .package ? " (bundle)" : ""
            print("\(lpad(ByteFormat.string(node.size), 9))  \(indent)\(node.name)\(mark)")
            if level + 1 < depth, node.kind == .directory { printLevel(child, level + 1) }
        }
    }
    printLevel(0, 0)
    let seconds = Date().timeIntervalSince(started)
    print("\n\(ByteFormat.string(tree.totalSize)) in \(tree.root.itemCount) files, \(tree.nodes.count) tree nodes, "
          + "\(String(format: "%.1f", seconds)) s (\(posix ? "readdir" : "getattrlistbulk")).")
    if !tree.inaccessible.isEmpty { print("\(tree.inaccessible.count) folders without access, e.g. \(tree.inaccessible.prefix(3).joined(separator: ", "))") }

case "large":
    let minimum = Int64(option("--min") ?? "50") ?? 50
    let services = demo ? DiskServices.inMemory(fileSystem) : MacDiskServices.live(home: home)
    let result = try await LargeFilesScanner(services: services, home: fileSystem.homeDirectory.path, minimumSize: minimum * 1_000_000)
        .scanToCompletion()
    let homePath = fileSystem.homeDirectory.path
    for item in result.items {
        print("\(lpad(ByteFormat.string(item.sizeBytes), 9))  \(pad(item.categoryID, 10)) \(pad(item.reason, 44)) \(PathFormat.abbreviated(item.url.path, home: homePath))")
    }
    print("\n\(CountFormat.items(result.items.count)), \(ByteFormat.about(result.totalBytes)).")

case "downloads":
    let scanner: AppScanner
    let sources: DownloadSourceReader
    if let demoHome {
        AppDemo.install(into: demoHome)
        sources = FakeHome.addDownloads(to: demoHome)
        scanner = AppScanner(fileSystem: demoHome, reader: AppDemo.reader(home: demoHome.homeDirectory.path),
                             homebrew: DemoHomebrew(fileSystem: demoHome))
    } else {
        sources = MacDownloadSources()
        scanner = AppScanner(fileSystem: fileSystem, reader: MacAppMetadataReader(), homebrew: MacHomebrewService())
    }
    let apps = await scanner.installedApps()
    let result = DownloadsScanner(fileSystem: fileSystem, sources: sources, installedApps: apps).scan()
    let homePath = fileSystem.homeDirectory.path
    for entry in result.downloads + result.mailAttachments {
        let detail = entry.kind == .installer ? (entry.installedApp.map { "installed: \($0)" } ?? "not installed") : (entry.source ?? "-")
        print("\(lpad(ByteFormat.string(entry.item.sizeBytes), 9))  \(pad(entry.kind.rawValue, 15)) \(pad(detail, 32)) \(PathFormat.abbreviated(entry.item.url.path, home: homePath))")
    }
    if result.downloadsUnreadable { print("~/Downloads is not readable (Files and Folders permission).") }
    if result.mailUnreadable { print("~/Library/Mail is not readable (needs Full Disk Access).") }
    print("\n\(CountFormat.items(result.downloads.count)) in Downloads (\(result.installers.count) installers), \(CountFormat.items(result.mailAttachments.count)) Mail attachments.")

case "ai":
    if let demoHome { FakeHome.addAIClutter(to: demoHome) }
    var running: Set<String> = []
    if !demo { running = await MainActor.run { RunningApps.bundleIdentifiers() } }
    let readData: @Sendable (URL) -> Data? = demo ? FakeHome.aiClutterReadData(home: fileSystem.homeDirectory.path) : MacSmallFileReader.read
    let result = AIClutterScanner(fileSystem: fileSystem, readData: readData, runningBundleIDs: running).scan()
    let homePath = fileSystem.homeDirectory.path
    for tool in result.tools {
        print("\(tool.name): \(ByteFormat.string(result.bytes(for: tool)))\(running.isDisjoint(with: tool.bundleIDs) ? "" : " (running)")")
        for entry in result.entries(for: tool) {
            let paths = entry.urls.count == 1 ? PathFormat.abbreviated(entry.urls[0].path, home: homePath) : "\(entry.urls.count) paths"
            let detail = entry.detail.map { " [\($0)]" } ?? ""
            print("  \(lpad(ByteFormat.string(entry.sizeBytes), 9))  \(pad(entry.kind.rawValue, 10)) \(pad(entry.risk.rawValue, 7)) \(entry.title)\(detail)  \(paths)")
        }
    }
    for url in result.inaccessible { print("not readable (needs Full Disk Access): \(PathFormat.abbreviated(url.path, home: homePath))") }
    print("\n\(result.entries.count) rows in \(result.tools.count) tools, \(ByteFormat.about(result.totalBytes)). Nothing was changed.")

case "dupes":
    let minimum = Int64(option("--min") ?? "100") ?? 100
    let services = demo ? DiskServices.inMemory(fileSystem) : MacDiskServices.live(home: home)
    let homePath = fileSystem.homeDirectory.path
    let reader: FileContentReader = demoHome.map { FakeHome.addDuplicates(to: $0) } ?? POSIXFileContentReader()
    let root = args.first.map { ($0 as NSString).expandingTildeInPath } ?? homePath
    let started = Date()
    var result: DuplicateScanResult?
    for try await event in DuplicateScanner(disk: services, reader: reader, home: homePath)
        .scan(options: DuplicateScanOptions(root: root, minimumSize: minimum * 1000)) {
        if case let .finished(r) = event { result = r }
    }
    guard let result else { exit(1) }
    for group in result.groups.prefix(60) {
        print("\(lpad(ByteFormat.string(group.wastedBytes), 9))  \(group.files.count)x \(group.displayName)")
        let keeper = DuplicateSelection.keeperIndex(in: group, rule: .smart, home: homePath)
        for (i, file) in group.files.enumerated() {
            let tags = (i == keeper ? " [keep]" : "") + (file.inCodeProject ? " [code project]" : "")
            print("             \(PathFormat.abbreviated(file.path, home: homePath))\(tags)")
        }
    }
    let seconds = Date().timeIntervalSince(started)
    print("\n\(result.groups.count) groups, \(ByteFormat.about(result.wastedBytes)) in extra copies, \(result.filesSeen) files seen, "
          + "\(String(format: "%.1f", seconds)) s. \(result.unreadable.count) unreadable, \(result.inaccessible.count) folders without access.")

case "similar":
    let level = SimilarityLevel(rawValue: option("--level") ?? "balanced") ?? .balanced
    let homePath = home.path
    let root = args.first.map { ($0 as NSString).expandingTildeInPath } ?? homePath + "/Pictures"
    let duplicates = DuplicateScanner(disk: MacDiskServices.live(home: home), reader: POSIXFileContentReader(), home: homePath)
    let started = Date()
    var result: SimilarPhotoResult?
    for try await event in SimilarPhotoScanner(duplicates: duplicates, extractor: VisionImageFeatures())
        .scan(options: DuplicateScanOptions(root: root, minimumSize: 50_000), level: level) {
        if case let .finished(r) = event { result = r }
    }
    guard let result else { exit(1) }
    for group in result.groups.prefix(40) {
        print("\(lpad(ByteFormat.string(group.extraBytes), 9))  \(group.photos.count) photos")
        for (i, photo) in group.photos.enumerated() {
            let score = photo.aesthetics.map { String(format: "aesth %.2f", $0) } ?? photo.sharpness.map { String(format: "sharp %.0f", $0) } ?? ""
            print("             \(String(format: "%.3f", photo.distance))  \(pad(score, 12)) \(PathFormat.abbreviated(photo.path, home: homePath))\(i == group.bestIndex ? " [best]" : "")")
        }
    }
    print("\n\(result.groups.count) groups from \(result.photosAnalyzed) photos in \(String(format: "%.1f", Date().timeIntervalSince(started))) s, "
          + "\(result.unreadable.count) unreadable.")

case "apps":
    let target = option("--leftovers")?.lowercased()
    let scanner: AppScanner
    if let demoHome {
        AppDemo.install(into: demoHome)
        scanner = AppScanner(fileSystem: demoHome, reader: AppDemo.reader(home: demoHome.homeDirectory.path),
                             homebrew: DemoHomebrew(fileSystem: demoHome))
    } else {
        scanner = AppScanner(fileSystem: fileSystem, reader: MacAppMetadataReader(), homebrew: MacHomebrewService())
    }
    var reports: [AppReport] = []
    var skipped: [URL] = []
    for try await event in scanner.scan() {
        switch event {
        case let .report(report): reports.append(report)
        case let .finished(inaccessible): skipped = inaccessible
        case .listed: break
        }
    }
    let homePath = fileSystem.homeDirectory.path
    if let target {
        let matches = reports.filter { $0.app.name.lowercased().contains(target) || $0.app.bundleID.lowercased() == target }
        if matches.isEmpty { print("No installed app matches \"\(target)\".") }
        for report in matches {
            let a = report.app
            print("\(a.name) \(a.version ?? "") (\(a.bundleID)), \(a.source.title)\(a.isProtected ? ", protected" : "")\(a.isDeletable ? "" : ", needs admin")")
            print("  \(lpad(ByteFormat.string(report.appBytes), 9))  app     \(PathFormat.abbreviated(a.url.path, home: homePath))")
            for l in report.leftovers {
                let admin = l.item.requiresAdmin ? " [admin]" : ""
                print("  \(lpad(ByteFormat.string(l.sizeBytes), 9))  \(pad(l.confidence.rawValue, 6))  \(PathFormat.abbreviated(l.url.path, home: homePath))\(admin)")
                print("             \(l.item.reason)")
            }
            if let cask = a.homebrewCask { print("  Homebrew: \(HomebrewCommand.uninstall(cask: cask.token, zap: true))") }
            print("")
        }
    } else {
        for r in reports.sorted(by: { $0.totalBytes > $1.totalBytes }) {
            let high = r.leftovers.filter { $0.confidence == .high }.count
            let low = r.leftovers.count - high
            print("\(lpad(ByteFormat.string(r.totalBytes), 9))  \(pad(r.app.source.title, 9)) \(pad(r.app.name, 32)) \(high) high, \(low) low\(r.app.isProtected ? "  (protected)" : "")")
        }
        print("\n\(reports.count) apps. Show details with: cleanctl apps --leftovers <name>")
    }
    if !skipped.isEmpty {
        print("Skipped \(skipped.count) locations without permission (grant Full Disk Access to your terminal to include them).")
    }

case "privacy":
    let reader: PrivacyDataReader
    let tccReader: TCCDatabaseReading
    let runner: ProcessRunning
    if let demoHome {
        PrivacyDemo.install(into: demoHome)
        reader = PrivacyDemo.Reader()
        tccReader = PrivacyDemo.TCCReader()
        runner = PrivacyDemo.ProcessRunner()
    } else {
        reader = MacPrivacyData()
        tccReader = MacPrivacyData()
        runner = FoundationProcessRunner()
    }
    let homePath = fileSystem.homeDirectory.path
    print("Browsers")
    let browsers = BrowserLocator(fileSystem: fileSystem, reader: reader).scan()
    if browsers.isEmpty { print("  none found") }
    for browser in browsers {
        let running = await MacAppProcessControl().isRunning(bundleID: browser.definition.bundleID)
        print("  \(browser.definition.name)\(running ? " (running)" : "")\(browser.isAccessible ? "" : ": no access, needs Full Disk Access")")
        for profile in browser.profiles {
            print("    \(profile.displayName)  \(PathFormat.abbreviated(profile.url.path, home: homePath))")
            for item in profile.items {
                let count = item.count.map { "\(CountFormat.grouped($0)) \(item.kind.unit)" } ?? ""
                let how = item.sql != nil ? "edit in place" : "\(item.files.count) files to Trash"
                print("      \(pad(item.kind.title, 22)) \(lpad(item.sizeBytes > 0 ? ByteFormat.string(item.sizeBytes) : "", 9))  \(pad(count, 16)) \(how)")
            }
        }
    }
    print("\nRecent items")
    let recent = RecentItemsLocator(fileSystem: fileSystem, reader: reader).scan()
    if !recent.isAccessible { print("  no access, needs Full Disk Access") } else if recent.isEmpty { print("  no lists") }
    for list in recent.lists {
        print("  \(pad(list.title, 40)) \(lpad(list.count.map { CountFormat.grouped($0) } ?? "?", 6)) items")
    }
    print("\nSaved Wi-Fi networks")
    let wifi = await WiFiNetworks(processRunner: runner, privileged: SimulatedPrivilegedRunner(), log: nil).listing()
    if let error = wifi.error { print("  \(error)") }
    for network in wifi.networks { print("  \(network.ssid)\(network.isCurrent ? "  (connected)" : "")") }
    print("\nApp permissions (TCC)")
    let tcc = TCCPermissions(reader: tccReader, processRunner: runner, privileged: SimulatedPrivilegedRunner(), log: nil, home: fileSystem.homeDirectory).snapshot()
    if let error = tcc.userError { print("  user database: \(error.localizedDescription)") }
    if let error = tcc.systemError { print("  system database: \(error.localizedDescription)") }
    for group in tcc.groups {
        let clients = group.entries.map { e -> String in
            let marks: [TCCAuthorization: String] = [.allowed: "+", .denied: "-", .limited: "~", .unknown: "?"]
            return (marks[e.authorization] ?? "?") + e.client + (e.indirectObject.map { " -> \($0)" } ?? "")
        }
        print("  \(pad(group.service.title, 22)) \(clients.joined(separator: ", "))")
    }

case "browsers":
    let automation = MacBrowserAutomation()
    let locator = BrowserLocator(fileSystem: fileSystem, reader: MacPrivacyData())
    let extensionReader = BrowserExtensionReader(locator: locator)
    let processes = MacProcessService()
    _ = processes.processes()
    try? await Task.sleep(for: .seconds(1))
    let all = processes.processes()
    for browser in BrowserDefinition.all {
        guard let path = automation.appPath(bundleID: browser.bundleID) else { continue }
        let pids = Set(automation.runningPIDs(bundleID: browser.bundleID))
        print("\(browser.name)  \(path)")
        if pids.isEmpty {
            print("  not running")
        } else {
            let usage = BrowserProcessMatcher.usage(appPath: path, mainPIDs: pids, processes: all,
                                                    responsiblePID: browser.engine == .safari ? { automation.responsiblePID($0) } : { _ in nil })
            print("  \(usage.processes.count) processes, \(ByteFormat.string(usage.memoryBytes)), CPU \(usage.cpu.map { String(format: "%.0f%%", $0 * 100) } ?? "?")")
            for kind in BrowserProcessKind.allCases where !usage.processes(kind).isEmpty {
                print("    \(pad(kind.title, 22)) \(lpad("\(usage.processes(kind).count)", 3))  \(ByteFormat.string(usage.memory(kind)))")
            }
            if flag("--tabs") {
                print("  automation: \(automation.access(bundleID: browser.bundleID, ask: true).rawValue)")
                do {
                    let tabs = try automation.tabs(browser)
                    print("  \(tabs.count) tabs, \(TabAnalysis.duplicates(tabs).count) duplicates")
                    for site in TabAnalysis.topSites(tabs) { print("    \(pad(site.host, 30)) \(site.count)") }
                } catch let error as BrowserTabError {
                    print("  tabs: \(error.description)")
                }
            }
        }
        let extensions = browser.engine == .safari ? automation.safariExtensions() : extensionReader.extensions(for: browser)
        let report = locator.report(for: browser)
        if report?.isAccessible == false { print("  profile folder not readable (Full Disk Access)") }
        if let report, report.isAccessible { print("  cache \(ByteFormat.string(report.bytes(.cache)))") }
        print("  \(extensions.count) extensions")
        for ext in extensions {
            let state = ext.isEnabled.map { $0 ? "on " : "off" } ?? "?  "
            print("    \(state) \(lpad(ext.sizeBytes > 0 ? ByteFormat.string(ext.sizeBytes) : "", 9))  \(pad(ext.name, 36)) \(ext.hasAllSitesAccess ? "all sites" : "")\(ext.containingApp.map { " (\($0))" } ?? "")")
        }
    }

case "cloud":
    let service: CloudService = demoHome != nil ? DemoCloudService() : MacCloudService()
    let started = Date()
    let found = service.scan()
    for folder in found.folders {
        let title = folder.provider.name + (folder.provider.account.map { " (\($0))" } ?? "")
        print("\(title)  \(folder.provider.roots.map(\.path).joined(separator: ", "))")
        if folder.unreadable { print("  not readable (Full Disk Access)"); continue }
        print("  on this Mac \(ByteFormat.string(folder.localBytes)) in \(folder.localFiles) files; cloud only \(ByteFormat.string(folder.cloudOnlyBytes)) in \(folder.cloudOnlyFiles) files; \(folder.unlistedFolders) folders not listed yet")
    }
    if let optimize = found.optimizeStorage { print("iCloud Optimize Mac Storage: \(optimize ? "on" : "off")") }
    print("\nLargest downloaded files:")
    for file in found.largeLocal.prefix(15) {
        print("  \(lpad(ByteFormat.string(file.sizeBytes), 9))  \(pad(file.providerName, 14)) \(file.url.path)")
    }
    print(String(format: "\n%d folders, %.2f s", found.folders.count, Date().timeIntervalSince(started)))

case "security":
    let service: SecurityService = demoHome != nil ? DemoSecurityService() : MacSecurityService()
    for check in service.protection() {
        print("\(pad(check.kind.title, 30)) \(pad(check.state.rawValue, 8)) \(check.detail)")
    }
    print("")
    for entry in service.otherPersistence() {
        print("\(pad(entry.kind.title, 22)) \(entry.name)\(entry.concern.map { "  [\($0)]" } ?? "")\n    \(entry.detail)")
    }

case "permissions":
    let tccReader: TCCDatabaseReading = demoHome != nil ? PrivacyDemo.TCCReader() : MacPrivacyData()
    let tcc = TCCPermissions(reader: tccReader, processRunner: FoundationProcessRunner(), privileged: SimulatedPrivilegedRunner(),
                             log: nil, home: fileSystem.homeDirectory).snapshot()
    if let error = tcc.userError { print("user database: \(error.localizedDescription)") }
    if let error = tcc.systemError { print("system database: \(error.localizedDescription)") }
    let marks: [TCCAuthorization: String] = [.allowed: "+", .denied: "-", .limited: "~", .unknown: "?"]
    for permissions in tcc.apps {
        let installed = permissions.clientIsPath ? FileManager.default.fileExists(atPath: permissions.client)
            : (demoHome != nil || AppNames.name(forBundleID: permissions.client) != nil)
        let name = permissions.clientIsPath ? AppNames.name(forPath: permissions.client)
            : (demoHome == nil ? AppNames.name(forBundleID: permissions.client) : nil) ?? permissions.client
        print("\(name)  [\(permissions.client)]\(installed ? "" : "  NOT INSTALLED")  \(permissions.granted.count)/\(permissions.entries.count) allowed")
        for entry in permissions.entries {
            let target = entry.indirectObject.map { " -> \($0)" } ?? ""
            print("  \(marks[entry.authorization] ?? "?") \(pad(entry.service.title + target, 40)) \(entry.scope.rawValue)\(entry.canReset ? "" : "  (System Settings only)")")
        }
    }
    print("\n\(tcc.apps.count) apps, \(tcc.apps.filter { !$0.granted.isEmpty }.count) with access")

case "updates", "leftovers":
    let noBrewUpdate = flag("--no-brew-update")
    let inventory: AppScanner
    if let demoHome {
        AppDemo.install(into: demoHome)
        OrphanDemo.install(into: demoHome)
        inventory = AppScanner(fileSystem: demoHome, reader: AppDemo.reader(home: demoHome.homeDirectory.path),
                               homebrew: DemoHomebrew(fileSystem: demoHome))
    } else {
        inventory = AppScanner(fileSystem: fileSystem, reader: MacAppMetadataReader(), homebrew: MacHomebrewService())
    }
    let installed = await inventory.installedApps()
    let homePath = fileSystem.homeDirectory.path
    if command == "updates" {
        let checker = demo ? UpdatesDemo.checker()
            : UpdateChecker(sparkle: MacSparkleInfoReader(), fetcher: URLSessionFeedFetcher(), homebrew: MacHomebrewUpdates(),
                            mas: MacMasService(), osVersion: MacSystemUpdateStatusReader.currentVersion(),
                            country: UpdateLinks.storeCountry, refreshHomebrew: !noBrewUpdate)
        let system = demo ? DemoSystemUpdateStatus().status() : MacSystemUpdateStatusReader().status()
        print("macOS \(system.currentVersion): \(system.pending.isEmpty ? "no pending updates" : system.pending.joined(separator: ", "))")
        let summary = await checker.checkToCompletion(apps: installed)
        for u in summary.updates {
            print("\(pad(u.source.title, 10)) \(pad(u.app.name, 32)) \(u.installedVersion) -> \(u.availableVersion)")
            if let cask = u.caskToken { print("           \(HomebrewUpdateCommand.upgrade(cask: cask))") }
        }
        for p in summary.problems { print("note: \(p.message)") }
        let counts = UpdateSource.allCases.compactMap { s in summary.checkedCounts[s].map { "\($0) \(s.title)" } }.joined(separator: ", ")
        print("\n\(summary.updates.count) updates. Checked: \(counts.isEmpty ? "nothing" : counts).")
    } else {
        let finder = demo
            ? OrphanFinder(fileSystem: fileSystem, readData: OrphanDemo.readData(home: homePath))
            : OrphanFinder(fileSystem: fileSystem, locator: MacBundleLocator(), readData: MacSmallFileReader.read)
        let result = finder.find(installedApps: installed)
        for g in result.groups {
            print("\(lpad(ByteFormat.string(g.totalBytes), 9))  \(pad(g.confidence.rawValue, 5)) \(g.name) (\(g.bundleIDs.joined(separator: ", "))): \(g.reason)")
            for item in g.items {
                print("             \(lpad(ByteFormat.string(item.sizeBytes), 9))  \(PathFormat.abbreviated(item.url.path, home: homePath))")
            }
        }
        print("\n\(result.groups.count) removed apps, \(ByteFormat.about(result.totalBytes)). Nothing was changed.")
        if !result.inaccessible.isEmpty {
            print("Skipped \(result.inaccessible.count) locations without permission (grant Full Disk Access to your terminal to include them).")
        }
    }

default:
    print(usage)
    exit(1)
}
