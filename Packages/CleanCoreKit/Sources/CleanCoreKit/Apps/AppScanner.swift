import Foundation

public enum AppScanEvent: Sendable {
    /// Apps are listed (metadata only, no sizes yet). The UI can show the list right away.
    case listed([InstalledApp])
    /// One app is sized and its leftovers are matched.
    case report(AppReport)
    /// Everything is done. `inaccessible`: leftover roots we could not read (Full Disk Access).
    case finished(inaccessible: [URL])
}

/// Inventory plus leftover matching (WP3). Pure logic over `FileSystem` and three small services,
/// so it runs on a fake home folder in tests and in demo mode.
public struct AppScanner: AppInventoryService {
    /// Folders searched for .app bundles, one level of subfolders deep ("/Applications/Utilities").
    public static let applicationFolders = ["/Applications", "~/Applications", "/System/Applications"]
    /// Apple apps outside /System that SIP still protects.
    public static let sipProtectedBundleIDs: Set<String> = ["com.apple.Safari"]

    public let fileSystem: FileSystem
    public let reader: AppMetadataReader
    public let homebrew: HomebrewService?
    public let roots: [LeftoverSearchRoot]
    public let applicationFolders: [String]
    /// Parallel bundle reads and size walks.
    public let concurrency: Int

    public init(
        fileSystem: FileSystem,
        reader: AppMetadataReader,
        homebrew: HomebrewService?,
        roots: [LeftoverSearchRoot] = LeftoverSearchRoot.standard,
        applicationFolders: [String] = AppScanner.applicationFolders,
        concurrency: Int = 4
    ) {
        self.fileSystem = fileSystem
        self.reader = reader
        self.homebrew = homebrew
        self.roots = roots
        self.applicationFolders = applicationFolders
        self.concurrency = max(1, concurrency)
    }

    // MARK: Inventory

    public func installedApps() async -> [InstalledApp] {
        let casks: [HomebrewCask]
        if let homebrew, homebrew.isAvailable {
            casks = await homebrew.installedCasks()
        } else {
            casks = []
        }
        var caskByAppName: [String: HomebrewCask] = [:]
        for cask in casks {
            for name in cask.appNames { caskByAppName[name.lowercased()] = cask }
        }
        let urls = bundleURLs()
        let reader = self.reader
        let metadata = await Self.mapConcurrently(urls, limit: concurrency) { reader.metadata(forAppAt: $0) }
        var apps: [InstalledApp] = []
        for (url, meta) in zip(urls, metadata) {
            guard let meta else { continue }
            apps.append(makeApp(url: url, meta: meta, cask: caskByAppName[url.lastPathComponent.lowercased()]))
        }
        return apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// .app bundles in the application folders. Symlinks are skipped (the link is not the app),
    /// and bundles are never entered, so nested helper apps are not listed.
    public func bundleURLs() -> [URL] {
        var result: [URL] = []
        var seen = Set<String>()
        func walk(_ dir: URL, depth: Int) {
            guard let children = try? fileSystem.contentsOfDirectory(at: dir) else { return }
            for child in children.sorted(by: { $0.path < $1.path }) {
                let name = child.lastPathComponent
                guard !name.hasPrefix("."), let info = try? fileSystem.info(at: child), !info.isSymlink, info.isDirectory else { continue }
                if name.lowercased().hasSuffix(".app") {
                    if seen.insert(child.path).inserted { result.append(child) }
                } else if depth < 1 {
                    walk(child, depth: depth + 1)
                }
            }
        }
        for folder in applicationFolders {
            walk(URL(fileURLWithPath: fileSystem.expandTilde(folder), isDirectory: true), depth: 0)
        }
        return result
    }

    func makeApp(url: URL, meta: AppBundleMetadata, cask: HomebrewCask?) -> InstalledApp {
        let path = url.path
        let inSystemLocation = !SafetyPolicy.systemAllowlist.contains { SafetyPolicy.isInside(path, $0) }
            && SafetyPolicy.systemBlocklist.contains { SafetyPolicy.isInside(path, $0) }
        let isProtected = meta.isProtected || inSystemLocation || Self.sipProtectedBundleIDs.contains(meta.bundleID)
        let source: AppSource
        if isProtected {
            source = .apple
        } else if fileSystem.exists(url.appendingPathComponent("Contents/_MASReceipt/receipt")) {
            source = .appStore
        } else if cask != nil {
            source = .homebrew
        } else if meta.bundleID.hasPrefix("com.apple.") {
            source = .apple
        } else {
            source = .direct
        }
        let fileName = (url.lastPathComponent as NSString).deletingPathExtension
        let alternates = (meta.alternateNames + [fileName]).filter { $0 != meta.name }
        return InstalledApp(
            url: url,
            bundleID: meta.bundleID,
            name: meta.name,
            alternateNames: Array(Set(alternates)).sorted(),
            version: meta.version,
            executableName: meta.executableName,
            teamID: meta.teamID,
            source: source,
            homebrewCask: source == .homebrew ? cask : nil,
            lastUsed: meta.lastUsed,
            isProtected: isProtected,
            isDeletable: meta.isDeletable
        )
    }

    // MARK: Leftovers

    public func buildIndex() -> LeftoverIndex {
        LeftoverIndex.build(roots: roots, fileSystem: fileSystem)
    }

    /// Sizes the bundle and the matched leftovers, and adds the Homebrew zap paths.
    public func report(for app: InstalledApp, matches: [LeftoverMatch]) -> AppReport {
        let fs = fileSystem
        let bundleSize = (try? fs.allocatedSizeRecursive(at: app.url)) ?? 0
        let bundleItem = ScanItem(
            url: app.url,
            sizeBytes: bundleSize,
            isDirectory: true,
            moduleID: .uninstaller,
            categoryID: "app-bundle",
            risk: .review,
            selectedByDefault: !app.isProtected,
            reason: app.isProtected ? "Protected by System Integrity Protection" : "The app itself",
            lastUsed: app.lastUsed,
            requiresAdmin: !app.isDeletable,
            mode: .trash
        )
        guard !app.isProtected else {
            return AppReport(app: app, bundleItem: bundleItem, leftovers: [])
        }

        var all = matches
        if let cask = app.homebrewCask {
            all = merge(all, zapMatches(for: cask))
        }
        let leftovers: [Leftover] = all.compactMap { match in
            guard let info = try? fs.info(at: match.url) else { return nil }
            let size = (try? fs.allocatedSizeRecursive(at: match.url)) ?? info.allocatedSize
            let item = ScanItem(
                url: match.url,
                sizeBytes: size,
                isDirectory: info.isDirectory && !info.isSymlink,
                moduleID: .uninstaller,
                categoryID: "app-leftover.\(match.location.rawValue)",
                risk: match.confidence == .high ? .review : .caution,
                selectedByDefault: match.confidence == .high,
                reason: match.reason,
                lastUsed: info.modified,
                requiresAdmin: match.requiresAdmin,
                mode: .trash
            )
            return Leftover(item: item, location: match.location, confidence: match.confidence)
        }
        .sorted { ($0.location.order, -$0.sizeBytes, $0.url.path) < ($1.location.order, -$1.sizeBytes, $1.url.path) }
        return AppReport(app: app, bundleItem: bundleItem, leftovers: leftovers)
    }

    /// Zap paths that exist and sit inside a leftover root. Paths elsewhere (like "~/.vscode")
    /// are left to `brew uninstall --zap`, which knows what it is doing with them.
    func zapMatches(for cask: HomebrewCask) -> [LeftoverMatch] {
        let fs = fileSystem
        var result: [LeftoverMatch] = []
        for pattern in cask.zapPaths {
            let expanded = fs.expandTilde(pattern)
            guard expanded.hasPrefix("/") else { continue }
            for url in Glob.expand(expanded, in: fs).matches {
                guard let root = roots.first(where: { SafetyPolicy.isStrictlyInside(url.path, fs.expandTilde($0.path)) }) else { continue }
                result.append(LeftoverMatch(url: url, location: root.location, confidence: .high,
                                            reason: "Listed by the Homebrew cask \(cask.token)", requiresAdmin: root.requiresAdmin))
            }
        }
        return result
    }

    /// Zap paths upgrade an existing low match to high, and are dropped when an existing match
    /// already contains them.
    func merge(_ matches: [LeftoverMatch], _ zap: [LeftoverMatch]) -> [LeftoverMatch] {
        var result = matches
        for z in zap {
            if let i = result.firstIndex(where: { $0.url.path == z.url.path }) {
                if result[i].confidence == .low { result[i] = z }
                continue
            }
            if result.contains(where: { SafetyPolicy.isStrictlyInside(z.url.path, $0.url.path) }) { continue }
            result.removeAll { SafetyPolicy.isStrictlyInside($0.url.path, z.url.path) }
            result.append(z)
        }
        return result
    }

    // MARK: Full scan

    /// List, then match leftovers for every app, then size apps in parallel and report each one.
    public func scan() -> AsyncThrowingStream<AppScanEvent, Error> {
        let scanner = self
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await scanner.run(continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(_ continuation: AsyncThrowingStream<AppScanEvent, Error>.Continuation) async throws {
        let scanner = self
        let apps = await scanner.installedApps()
        try Task.checkCancellation()
        continuation.yield(.listed(apps))
        let index = scanner.buildIndex()
        let assignment = LeftoverMatcher(apps: apps).assign(index)
        try Task.checkCancellation()
        try await withThrowingTaskGroup(of: AppReport.self) { group in
            var iterator = apps.makeIterator()
            func addNext() -> Bool {
                guard let app = iterator.next() else { return false }
                let matches = assignment.byApp[app.id] ?? []
                group.addTask {
                    try Task.checkCancellation()
                    return scanner.report(for: app, matches: matches)
                }
                return true
            }
            for _ in 0..<scanner.concurrency {
                if !addNext() { break }
            }
            while let report = try await group.next() {
                continuation.yield(.report(report))
                _ = addNext()
            }
        }
        continuation.yield(.finished(inaccessible: index.inaccessible))
    }

    /// Order-preserving concurrent map with at most `limit` tasks in flight.
    static func mapConcurrently<T: Sendable, R: Sendable>(_ input: [T], limit: Int, _ transform: @escaping @Sendable (T) -> R) async -> [R] {
        await withTaskGroup(of: (Int, R).self) { group in
            var results = [R?](repeating: nil, count: input.count)
            var next = 0
            func addNext() {
                guard next < input.count else { return }
                let i = next
                let value = input[i]
                group.addTask { (i, transform(value)) }
                next += 1
            }
            for _ in 0..<max(1, limit) { addNext() }
            while case let (i, r)? = await group.next() {
                results[i] = r
                addNext()
            }
            return results.map { $0! }
        }
    }
}

public extension AppScanner {
    /// Removal policy for the uninstaller: bundles in the application folders and the
    /// leftover roots. The system blocklist (/System, /Applications/Utilities, ...) still wins.
    func removalPolicy(exclusions: [String] = []) -> SafetyPolicy {
        let appRoots = applicationFolders.filter { !$0.hasPrefix("/System") }
        return SafetyPolicy(home: fileSystem.homeDirectory.path,
                            allowedRoots: appRoots + roots.map(\.path),
                            userExclusions: exclusions)
    }
}

/// What to remove for an app. Pure, so the selection rules are tested.
public enum AppRemovalPlan {
    public enum Kind: Sendable {
        /// The bundle and the selected leftovers.
        case uninstall
        /// Selected data only. The bundle and its background components stay, so the app still works.
        case reset
    }

    public static func items(for report: AppReport, selected: Set<ScanItem.ID>, kind: Kind) -> [ScanItem] {
        guard !report.app.isProtected else { return [] }
        let leftovers = report.leftovers.filter { selected.contains($0.id) }
        switch kind {
        case .uninstall:
            return [report.bundleItem] + leftovers.map(\.item)
        case .reset:
            return leftovers.filter { !$0.location.isComponent }.map(\.item)
        }
    }

    /// Selected user launch agents, unloaded with launchctl before their plists go to the Trash.
    public static func launchAgentsToUnload(in items: [ScanItem]) -> [URL] {
        items.filter { $0.categoryID == "app-leftover.\(LeftoverLocation.launchAgents.rawValue)" && !$0.requiresAdmin && $0.url.pathExtension == "plist" }
            .map(\.url)
    }
}
