import Foundation

/// Generic scanner driven by `CleanupRule`s. This is the reference module for WP0:
/// System Junk (WP1) extends it with more rules and special cases.
public struct RuleScanner: Scanner {
    public let moduleID: ModuleID
    public let rules: [CleanupRule]
    public let fileSystem: FileSystem

    public init(moduleID: ModuleID = .junk, rules: [CleanupRule], fileSystem: FileSystem) {
        self.moduleID = moduleID
        self.rules = rules.filter { $0.module == moduleID }
        self.fileSystem = fileSystem
    }

    public func scan(options: ScanOptions) -> AsyncThrowingStream<ScanEvent, Error> {
        let rules = self.rules
        let fs = self.fileSystem
        let module = self.moduleID
        return AsyncThrowingStream { continuation in
            let task = Task {
                let started = options.now
                var items: [ScanItem] = []
                var inaccessible: [URL] = []
                var bytes: Int64 = 0
                // A path matched by two rules is reported once, by the first rule in the file.
                var seenPaths = Set<String>()
                let policy = SafetyPolicy.forRules(rules, home: fs.homeDirectory.path, exclusions: options.exclusions)

                for (index, rule) in rules.enumerated() {
                    try Task.checkCancellation()
                    if let skip = rule.skipIfRunning, !options.runningBundleIDs.isDisjoint(with: skip) {
                        continue
                    }
                    for pattern in rule.paths {
                        let expansion = Glob.expand(fs.expandTilde(pattern), in: fs)
                        inaccessible.append(contentsOf: expansion.inaccessible)
                        for url in expansion.matches {
                            try Task.checkCancellation()
                            let name = url.lastPathComponent
                            if let excludes = rule.exclude, excludes.contains(where: { Glob.matches(name, pattern: $0) }) {
                                continue
                            }
                            guard !seenPaths.contains(url.path), let info = try? fs.info(at: url) else { continue }
                            if let minAge = rule.minAgeDays, let modified = info.modified,
                               options.now.timeIntervalSince(modified) < Double(minAge) * 86_400 {
                                continue
                            }
                            // Never offer what the remover would refuse anyway.
                            guard policy.check(url, mode: rule.mode).isAllowed else { continue }
                            let size = (try? fs.allocatedSizeRecursive(at: url)) ?? info.allocatedSize
                            if size == 0 { continue }
                            let item = ScanItem(
                                url: url,
                                sizeBytes: size,
                                isDirectory: info.isDirectory && !info.isSymlink,
                                moduleID: module,
                                categoryID: rule.id,
                                risk: rule.risk,
                                reason: rule.reason,
                                lastUsed: info.modified,
                                requiresAdmin: rule.needsAdmin,
                                mode: rule.mode
                            )
                            items.append(item)
                            seenPaths.insert(url.path)
                            bytes += size
                            continuation.yield(.progress(ScanProgress(
                                moduleID: module,
                                currentPath: url.path,
                                itemsFound: items.count,
                                bytesFound: bytes,
                                fraction: Double(index) / Double(max(rules.count, 1))
                            )))
                        }
                    }
                }
                let result = ScanResult(
                    moduleID: module,
                    startedAt: started,
                    finishedAt: Date(),
                    items: items.sorted { $0.sizeBytes > $1.sizeBytes },
                    inaccessible: inaccessible
                )
                continuation.yield(.finished(result))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

public extension Scanner {
    /// Convenience for callers that only need the final result (CLI, tests).
    func scanToCompletion(options: ScanOptions = ScanOptions()) async throws -> ScanResult {
        for try await event in scan(options: options) {
            if case let .finished(result) = event { return result }
        }
        throw CancellationError()
    }
}
