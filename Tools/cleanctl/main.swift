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
    rules = try JunkRules.bundled(variables: demo ? FakeHome.junkVariables : JunkRules.liveVariables())
} catch {
    FileHandle.standardError.write(Data("Could not load rules: \(error)\n".utf8))
    exit(2)
}

let home = FileManager.default.homeDirectoryForCurrentUser
let fileSystem: FileSystem
let operations: FileOperations
if demo {
    let fake = FakeHome.makeWithJunk()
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
        for item in result.items {
            print("\(pad(item.risk.rawValue, 8)) \(lpad(ByteFormat.string(item.sizeBytes), 9))  \(pad(item.categoryID, 22)) \(PathFormat.abbreviated(item.url.path, home: homePath))")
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
    let report = await JunkRemovalPlan.run(items, preferTrash: true, dryRun: !execute, remover: remover)
    print("\(report.dryRun ? "Dry run: would remove" : "Removed") \(CountFormat.items(report.succeeded.count)), \(ByteFormat.about(report.freedBytesEstimated)).")
    for failure in report.failed { print("  failed: \(failure.path): \(failure.message)") }
    if !report.skippedNeedsAdmin.isEmpty { print("  skipped \(report.skippedNeedsAdmin.count) items that need admin rights") }
    if report.dryRun { print("Nothing changed. Add --execute to remove these items (to the Trash, except Trash contents).") }

case "history":
    let limit = Int(option("--limit") ?? "20") ?? 20
    let records = (try? log.readAll()) ?? []
    for r in records.suffix(limit).reversed() {
        let when = r.date.formatted(date: .abbreviated, time: .shortened)
        print("\(pad(when, 22)) \(pad(r.module.rawValue, 12)) \(r.dryRun ? "dry-run" : r.mode.rawValue) \(lpad("\(r.succeededCount)", 6)) items \(lpad(ByteFormat.string(r.bytesMeasured ?? r.bytesEstimated), 9))")
    }
    if records.isEmpty { print("No operations logged yet.") }

default:
    print(usage)
    exit(1)
}
