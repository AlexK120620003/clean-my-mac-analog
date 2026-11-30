import Foundation

/// Reads the catalog's folders and Ollama's model store. Read-only and synchronous;
/// callers run it off the main thread.
public struct AIClutterScanner: Sendable {
    public let fileSystem: FileSystem
    /// Small file contents (Ollama manifests). Returns nil for missing or unreadable files.
    public let readData: @Sendable (URL) -> Data?
    public let rules: [AIClutterRule]
    /// Bundle IDs of apps running now: their entries are not pre-selected.
    public let runningBundleIDs: Set<String>

    public init(fileSystem: FileSystem, readData: @escaping @Sendable (URL) -> Data?,
                rules: [AIClutterRule] = AIClutterCatalog.rules, runningBundleIDs: Set<String> = []) {
        self.fileSystem = fileSystem
        self.readData = readData
        self.rules = rules
        self.runningBundleIDs = runningBundleIDs
    }

    var home: String { DiskPath.normalize(fileSystem.homeDirectory.path) }

    public func scan() -> AIClutterScanResult {
        var entries: [AIClutterEntry] = []
        var inaccessible: [URL] = []

        let ollama = OllamaModelFinder(fileSystem: fileSystem, readData: readData).find()
        entries += ollama

        for rule in rules {
            guard let tool = AIClutterCatalog.tool(rule.toolID) else { continue }
            var matches: [URL] = []
            for pattern in rule.paths {
                let expansion = Glob.expand(fileSystem.expandTilde(pattern), in: fileSystem)
                inaccessible += expansion.inaccessible
                var found = expansion.matches
                if rule.keepNewest { found = Self.droppingNewest(found) }
                matches += found
            }
            var items: [ScanItem] = []
            for url in matches {
                guard let info = try? fileSystem.info(at: url), !info.isSymlink else { continue }
                if info.isDirectory {
                    do { _ = try fileSystem.contentsOfDirectory(at: url) } catch FileSystemError.permissionDenied {
                        inaccessible.append(url)
                        continue
                    } catch { continue }
                }
                let size = info.isDirectory ? ((try? fileSystem.allocatedSizeRecursive(at: url)) ?? info.allocatedSize) : info.allocatedSize
                guard size > 0 else { continue }
                items.append(item(url, size: size, isDirectory: info.isDirectory, modified: info.modified, rule: rule, tool: tool))
            }
            guard !items.isEmpty else { continue }
            switch rule.rows {
            case let .combined(title):
                entries.append(AIClutterEntry(id: rule.id, tool: tool, kind: rule.kind, title: title, reason: rule.reason, items: items))
            case .each:
                for item in items {
                    let (title, detail) = Self.title(for: item.url, rule: rule, home: home, fileSystem: fileSystem)
                    entries.append(AIClutterEntry(id: item.id, tool: tool, kind: rule.kind, title: title, detail: detail,
                                                  reason: rule.reason, items: [item]))
                }
            }
        }
        entries.sort { $0.tool.id == $1.tool.id ? $0.sizeBytes > $1.sizeBytes : $0.tool.id < $1.tool.id }
        return AIClutterScanResult(entries: entries, inaccessible: Array(Set(inaccessible)).sorted { $0.path < $1.path })
    }

    func item(_ url: URL, size: Int64, isDirectory: Bool, modified: Date?, rule: AIClutterRule, tool: AITool) -> ScanItem {
        let running = !Set(tool.bundleIDs).isDisjoint(with: runningBundleIDs)
        return ScanItem(url: url, sizeBytes: size, isDirectory: isDirectory, moduleID: .aiClutter, categoryID: rule.id,
                        risk: rule.kind.risk, selectedByDefault: rule.kind.risk == .safe && !running,
                        reason: rule.reason, lastUsed: modified, mode: .trash)
    }

    /// Leaves out the highest version ("2.1.331" over "2.1.40"): the one the tool runs now.
    static func droppingNewest(_ urls: [URL]) -> [URL] {
        guard urls.count > 1 else { return [] }
        let newest = urls.max { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedAscending }
        return urls.filter { $0 != newest }
    }

    // MARK: Row titles

    static func title(for url: URL, rule: AIClutterRule, home: String, fileSystem: FileSystem) -> (String, String?) {
        let name = url.lastPathComponent
        switch rule.id {
        case "hf-hub":
            return HuggingFaceName.parse(name)
        case "lmstudio-models":
            return (url.deletingLastPathComponent().lastPathComponent + "/" + name, nil)
        case "claudecode-projects":
            return (ClaudeProjectName.path(for: name, home: home, fileSystem: fileSystem), nil)
        case "claude-old-versions", "claudecode-old-versions":
            let parent = url.deletingLastPathComponent().lastPathComponent
            return ("Claude Code \(name)", parent == "claude-code-vm" ? "VM build" : nil)
        default:
            return (name, nil)
        }
    }
}

/// "models--meta-llama--Llama-3.2-1B" -> ("meta-llama/Llama-3.2-1B", nil); datasets and spaces get a tag.
public enum HuggingFaceName {
    public static func parse(_ folder: String) -> (String, String?) {
        let parts = folder.components(separatedBy: "--")
        guard parts.count >= 2 else { return (folder, nil) }
        let repo = parts.dropFirst().joined(separator: "/")
        switch parts[0] {
        case "datasets": return (repo, "Dataset")
        case "spaces": return (repo, "Space")
        default: return (repo, nil)
        }
    }
}

/// Claude Code names a project folder after its path with "/" (and other symbols) turned
/// into "-": "/Users/alex/Programs/clean-my-mac" -> "-Users-alex-Programs-clean-my-mac". The
/// dashes are ambiguous, so the path is rebuilt only where folders exist on disk.
public enum ClaudeProjectName {
    public static func path(for folder: String, home: String, fileSystem: FileSystem) -> String {
        let tokens = folder.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard tokens.first == "" else { return folder }
        if let resolved = resolve(Array(tokens.dropFirst()), base: "", fileSystem: fileSystem, depth: 0) {
            return PathFormat.abbreviated(resolved, home: home)
        }
        // Folder no longer exists: show the name without the home prefix.
        let homePrefix = home.replacingOccurrences(of: "/", with: "-") + "-"
        return folder.hasPrefix(homePrefix) ? "~/" + folder.dropFirst(homePrefix.count) : folder
    }

    /// Joins tokens into existing directories, trying "-" inside names before "/" between them.
    static func resolve(_ tokens: [String], base: String, fileSystem: FileSystem, depth: Int) -> String? {
        guard !tokens.isEmpty else { return base.isEmpty ? nil : base }
        guard depth < 24 else { return nil }
        for count in stride(from: tokens.count, through: 1, by: -1) {
            let name = tokens.prefix(count).joined(separator: "-")
            guard !name.isEmpty else { continue }
            let candidate = base + "/" + name
            guard let info = try? fileSystem.info(at: URL(fileURLWithPath: candidate)), info.isDirectory else { continue }
            if let full = resolve(Array(tokens.dropFirst(count)), base: candidate, fileSystem: fileSystem, depth: depth + 1) {
                return full
            }
        }
        return nil
    }
}
