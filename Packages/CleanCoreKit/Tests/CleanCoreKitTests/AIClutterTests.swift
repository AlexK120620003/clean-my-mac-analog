import Foundation
import Testing
@testable import CleanCoreKit

// AI Clutter: models, caches, logs and chats of AI tools.

private let home = "/Users/alex"

private func demoScan(running: Set<String> = []) -> (InMemoryFileSystem, AIClutterScanResult) {
    let fs = InMemoryFileSystem(home: home)
    FakeHome.addAIClutter(to: fs)
    let result = AIClutterScanner(fileSystem: fs, readData: FakeHome.aiClutterReadData(home: home), runningBundleIDs: running).scan()
    return (fs, result)
}

@Suite("AI Clutter scanning")
struct AIClutterScannerTests {
    @Test func findsEveryToolInTheFixture() {
        let (_, result) = demoScan()
        #expect(Set(result.tools.map(\.id)) == ["ollama", "huggingface", "claude", "claudecode", "cursor", "chatgpt"])
        #expect(result.tools.first?.id == "ollama")   // biggest first
        #expect(result.inaccessible.isEmpty)
    }

    @Test func ollamaModelsCountOnlyTheBlobsTheyOwn() {
        let (_, result) = demoScan()
        let models = result.entries(for: AIClutterCatalog.ollama).filter { $0.kind == .model }
        #expect(Set(models.map(\.title)) == ["llama3.2:3b", "llama3.2-vision:latest"])
        let vision = models.first { $0.title == "llama3.2-vision:latest" }!
        // Manifest + config + own layer; the shared 12 MB layer stays.
        #expect(vision.items.count == 3)
        #expect(vision.sizeBytes == 7_800_000_000 + 1_000 + 1_000)
        #expect(vision.detail == "Shares 12 MB with other models")
        #expect(!vision.items.contains { $0.url.lastPathComponent == "sha256-5ha2" })
        #expect(vision.items.allSatisfy { !$0.selectedByDefault && $0.risk == .review })
    }

    @Test func ollamaNames() {
        #expect(OllamaModelFinder.displayName(["registry.ollama.ai", "library", "llama3.2", "3b"]) == "llama3.2:3b")
        #expect(OllamaModelFinder.displayName(["registry.ollama.ai", "jmorgan", "mixtral", "latest"]) == "jmorgan/mixtral:latest")
        #expect(OllamaModelFinder.displayName(["hf.co", "bartowski", "Qwen-GGUF", "Q4_K_M"]) == "hf.co/bartowski/Qwen-GGUF:Q4_K_M")
    }

    @Test func unreadableManifestIsSkipped() {
        let fs = InMemoryFileSystem(home: home)
        FakeHome.addAIClutter(to: fs)
        let result = AIClutterScanner(fileSystem: fs, readData: { _ in nil }).scan()
        #expect(result.entries.filter { $0.tool.id == "ollama" && $0.kind == .model }.isEmpty)
    }

    @Test func huggingFaceRepos() {
        let (_, result) = demoScan()
        let rows = result.entries(for: AIClutterCatalog.huggingFace)
        #expect(rows.map(\.title) == ["openai/whisper-large-v3", "mozilla-foundation/common_voice"])
        #expect(rows.map(\.detail) == [nil, "Dataset"])
        let space = HuggingFaceName.parse("spaces--team--demo")
        #expect(space.0 == "team/demo")
        #expect(space.1 == "Space")
    }

    @Test func cachesAreCombinedAndPreselected() {
        let (_, result) = demoScan()
        let cache = result.entries.first { $0.id == "claude-cache" }!
        #expect(cache.title == "App cache")
        #expect(cache.items.map(\.url.lastPathComponent).sorted() == ["Cache", "Code Cache"])
        #expect(cache.items.allSatisfy { $0.selectedByDefault })
    }

    @Test func runningAppIsNotPreselected() {
        let (_, result) = demoScan(running: ["com.anthropic.claudefordesktop"])
        let cache = result.entries.first { $0.id == "claude-cache" }!
        #expect(cache.items.allSatisfy { !$0.selectedByDefault })
    }

    @Test func newestVersionStays() {
        let (_, result) = demoScan()
        let old = result.entries(for: AIClutterCatalog.claude).filter { $0.kind == .oldVersion }
        #expect(old.map(\.title) == ["Claude Code 2.1.300"])
        let urls = [URL(fileURLWithPath: "/v/2.1.40"), URL(fileURLWithPath: "/v/2.1.331"), URL(fileURLWithPath: "/v/2.1.9")]
        #expect(AIClutterScanner.droppingNewest(urls).map(\.lastPathComponent) == ["2.1.40", "2.1.9"])
        #expect(AIClutterScanner.droppingNewest([urls[0]]).isEmpty)
    }

    @Test func claudeCodeProjectsAreNamedAfterTheirFolder() {
        let (_, result) = demoScan()
        let chats = result.entries(for: AIClutterCatalog.claudeCode)
        #expect(chats.allSatisfy { $0.kind == .history && $0.risk == .review })
        // "diploma" exists on disk; "old-prototype" does not, so its dashes stay as they are.
        #expect(Set(chats.map(\.title)) == ["~/Programs/diploma", "~/Programs-old-prototype"])
        #expect(chats.first { $0.title == "~/Programs-old-prototype" }?.detail == "Folder not found")
        #expect(chats.first { $0.title == "~/Programs/diploma" }?.detail == nil)
    }

    @Test func claudeProjectPathKeepsDashesInsideNames() {
        let fs = InMemoryFileSystem(home: home)
        fs.addDirectory(home + "/Programs/clean-my-mac-analog")
        #expect(ClaudeProjectName.path(for: "-Users-alex-Programs-clean-my-mac-analog", home: home, fileSystem: fs) == "~/Programs/clean-my-mac-analog")
        fs.addDirectory("/Volumes/MSI DATAMAG/Programs/Product.Practice")
        fs.addDirectory(home + "/.config/app")
        fs.addDirectory(home + "/Учёба")
        #expect(ClaudeProjectName.resolve("-Volumes-MSI-DATAMAG-Programs-Product-Practice", fileSystem: fs) == "/Volumes/MSI DATAMAG/Programs/Product.Practice")
        #expect(ClaudeProjectName.resolve("-Users-alex--config-app", fileSystem: fs) == home + "/.config/app")
        #expect(ClaudeProjectName.resolve("-Users-alex------", fileSystem: fs) == home + "/Учёба")
        #expect(ClaudeProjectName.resolve("-Users-alex-Programs-gone", fileSystem: fs) == nil)
    }

    @Test func emptyHomeFindsNothing() {
        let fs = InMemoryFileSystem(home: home)
        let result = AIClutterScanner(fileSystem: fs, readData: { _ in nil }).scan()
        #expect(result.entries.isEmpty)
        #expect(result.totalBytes == 0)
    }

    @Test func protectedFolderIsReportedNotSkippedSilently() {
        let fs = InMemoryFileSystem(home: home)
        fs.addDirectory(home + "/Library/Logs/Claude", readable: false)
        let result = AIClutterScanner(fileSystem: fs, readData: { _ in nil }).scan()
        #expect(result.inaccessible.map(\.path) == [home + "/Library/Logs/Claude"])
    }
}

@Suite("AI Clutter removal policy")
struct AIClutterPolicyTests {
    let policy = AIClutterCatalog.policy(home: home)

    func allowed(_ path: String) -> Bool { policy.check(URL(fileURLWithPath: path), mode: .trash).isAllowed }

    @Test func everyScannedItemIsRemovable() {
        let (_, result) = demoScan()
        for item in result.entries.flatMap(\.items) {
            #expect(allowed(item.url.path), "\(item.url.path)")
        }
    }

    @Test func staysInsideTheCatalog() {
        #expect(!allowed(home + "/.ollama/models"))
        #expect(!allowed(home + "/.ollama/id_ed25519"))
        #expect(!allowed(home + "/.claude/settings.json"))
        #expect(!allowed(home + "/Library/Application Support/Claude/config.json"))
        #expect(!allowed(home + "/Library/Application Support/Claude/vm_bundles"))
        #expect(!allowed(home + "/.cache/huggingface/token"))
        #expect(allowed(home + "/Library/Application Support/Claude/Cache"))
    }

    @Test func exclusionsWin() {
        let excluded = AIClutterCatalog.policy(home: home, exclusions: ["~/.claude/projects"])
        #expect(!excluded.check(URL(fileURLWithPath: home + "/.claude/projects/-Users-alex-x"), mode: .trash).isAllowed)
    }

    @Test func removalGoesToTrashAndCanBeUndone() async {
        let (fs, result) = demoScan()
        let model = result.entries.first { $0.title == "llama3.2-vision:latest" }!
        let remover = SafeRemover(fileSystem: fs, operations: fs, policy: policy, log: nil)
        let report = await remover.remove(RemoveRequest(items: model.items, modeOverride: .trash, dryRun: false))
        #expect(report.failed.isEmpty)
        #expect(report.succeeded.count == 3)
        #expect(fs.exists(URL(fileURLWithPath: home + "/.ollama/models/blobs/sha256-5ha2")))   // shared layer kept
        #expect(!fs.exists(URL(fileURLWithPath: home + "/.ollama/models/blobs/sha256-b22b")))
        #expect(remover.restore(report.trashed).isEmpty)
        #expect(fs.exists(URL(fileURLWithPath: home + "/.ollama/models/blobs/sha256-b22b")))
    }
}

@Suite("AI Clutter and System Junk do not overlap")
struct AIClutterJunkOverlapTests {
    @Test func ownedNamesAreTheFirstFolderOfEachRulePath() {
        let caches = AIClutterCatalog.ownedNames(in: "~/Library/Caches")
        #expect(caches.contains("claude-cli-nodejs") && caches.contains("Codex") && caches.contains("com.openai.codex"))
        #expect(caches.contains("com.anthropic.claudefordesktop"))
        let logs = AIClutterCatalog.ownedNames(in: "~/Library/Logs")
        #expect(logs == ["Claude", "com.openai.codex"])
        #expect(AIClutterCatalog.ownedNames(in: "~/Library/Nothing").isEmpty)
    }

    @Test func junkRulesExcludeWhatAIClutterOwns() throws {
        let rules = try JunkRules.bundled(variables: ["TMPDIR": "/private/var/folders/x/y/T"])
        let caches = try #require(rules.first { $0.paths.contains("~/Library/Caches/*") })
        let logs = try #require(rules.first { $0.paths.contains("~/Library/Logs/*") })
        for name in AIClutterCatalog.ownedNames(in: "~/Library/Caches") {
            #expect(caches.exclude?.contains { Glob.matches(name, pattern: $0) } == true, "\(name) would be counted twice")
        }
        for name in AIClutterCatalog.ownedNames(in: "~/Library/Logs") {
            #expect(logs.exclude?.contains { Glob.matches(name, pattern: $0) } == true, "\(name) would be counted twice")
        }
        // The rule's own excludes stay.
        #expect(caches.exclude?.contains("com.apple.*") == true && logs.exclude?.contains("DiagnosticReports") == true)
    }

    @Test func claudeVirtualMachineIsListedAndNeverPreselected() throws {
        let rule = try #require(AIClutterCatalog.rules.first { $0.id == "claude-vm" })
        #expect(rule.kind == .virtualMachine && rule.kind.risk == .review)
        #expect(rule.paths == ["~/Library/Application Support/Claude/vm_bundles/*"])
    }
}
