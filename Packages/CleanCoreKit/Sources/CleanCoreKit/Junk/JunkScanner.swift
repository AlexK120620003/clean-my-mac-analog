import Foundation

/// System Junk scanner (WP1). Runs the JSON rules through `RuleScanner`, then applies the
/// junk-specific special cases that cannot be expressed as data:
/// - caches of apps that are running right now are left alone (the app would rewrite them
///   immediately, and pulling files from under a running app can confuse it).
public struct JunkScanner: Scanner {
    public let moduleID: ModuleID = .junk
    public let rules: [CleanupRule]
    public let fileSystem: FileSystem

    public init(rules: [CleanupRule], fileSystem: FileSystem) {
        self.rules = rules.filter { $0.module == .junk }
        self.fileSystem = fileSystem
    }

    public func scan(options: ScanOptions) -> AsyncThrowingStream<ScanEvent, Error> {
        let inner = RuleScanner(moduleID: .junk, rules: rules, fileSystem: fileSystem)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await event in inner.scan(options: options) {
                        switch event {
                        case .progress:
                            continuation.yield(event)
                        case let .finished(result):
                            continuation.yield(.finished(JunkScanner.postProcess(result, options: options)))
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Pure post-processing step, separate so it can be tested on its own.
    public static func postProcess(_ result: ScanResult, options: ScanOptions) -> ScanResult {
        let running = options.runningBundleIDs
        let items = result.items.filter { item in
            // Cache folders are named after the bundle id: ~/Library/Caches/com.spotify.client.
            !running.contains(item.url.lastPathComponent)
        }
        return ScanResult(
            moduleID: result.moduleID,
            startedAt: result.startedAt,
            finishedAt: result.finishedAt,
            items: items,
            inaccessible: result.inaccessible
        )
    }
}
