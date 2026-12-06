import Foundation

// WP9 (Leftovers): data in ~/Library from apps that are no longer installed.
// Pure logic over `FileSystem`, so it runs on a fake home folder in tests and demo mode.

/// Leftovers that probably belong to one removed app.
public struct OrphanGroup: Identifiable, Sendable, Hashable {
    /// Stable across rescans: the vendor or bundle ID key the group was built from.
    public let id: String
    /// Best guess at the app's name ("Zoom" from "us.zoom.xos"). It is a guess, the UI says so.
    public let name: String
    /// Bundle IDs seen in the entry names, for the row subtitle.
    public let bundleIDs: [String]
    public let confidence: LeftoverConfidence
    /// Why the group got its confidence, shown under the name.
    public let reason: String
    public let items: [ScanItem]

    public init(id: String, name: String, bundleIDs: [String], confidence: LeftoverConfidence, reason: String, items: [ScanItem]) {
        self.id = id
        self.name = name
        self.bundleIDs = bundleIDs
        self.confidence = confidence
        self.reason = reason
        self.items = items
    }

    public var totalBytes: Int64 { items.reduce(0) { $0 + $1.sizeBytes } }
    public var lastModified: Date? { items.compactMap(\.lastUsed).max() }
}

public struct OrphanScanResult: Sendable {
    public let groups: [OrphanGroup]
    /// Roots we could not list (Full Disk Access). Shown as "No access", never as "nothing found".
    public let inaccessible: [URL]
    public let finishedAt: Date

    public var totalBytes: Int64 { groups.reduce(0) { $0 + $1.totalBytes } }
}

/// Finds leftovers of removed apps.
///
/// It starts from the entries `LeftoverMatcher` leaves unowned (no installed app claims them,
/// Apple's own are already out) and keeps only what it can tie to a specific app:
/// - Names shaped like a bundle ID ("us.zoom.xos", "com.spotify.client.plist",
///   "group.com.x.app", "<TEAMID>.com.x.app"), grouped by vendor ("us.zoom").
/// - Plain folder names ("zoom.us", "Spotify") only when they name a vendor or app already
///   found as a bundle ID. A plain name alone is too often a system or shared folder.
///
/// Entries are dropped when LaunchServices knows an app with that bundle ID (it is installed
/// somewhere else), when a launch agent's program still exists (Homebrew services, updaters),
/// or when the vendor or app word is the name of an installed app (its helpers and updaters).
///
/// High confidence needs evidence that an app bundle once lived here (a sandbox container,
/// saved window state, or the same ID in two places, or a launch agent whose program is gone)
/// and nothing touched in the last `recentDays`. Nothing is ever pre-selected (brief 5.10).
public struct OrphanFinder: Sendable {
    public let fileSystem: FileSystem
    public let roots: [LeftoverSearchRoot]
    public let locator: BundleLocating?
    /// Reads a file's contents (launch agent plists). nil in tests that do not need it.
    public let readData: (@Sendable (URL) -> Data?)?
    public let now: Date
    public let recentDays: Double

    /// The user's own Library only (PLAN.md: "поиск сирот в ~/Library").
    public static let userRoots: [LeftoverSearchRoot] = LeftoverSearchRoot.standard.filter { !$0.requiresAdmin }

    /// Vendors that are system components or shared runtimes, never a removed app.
    static let ignoredPrefixes: [String] = [
        "com.apple", "is.workflow", "org.cups", "com.openssh", "org.openbsd", "org.openjdk", "com.oracle.java", "net.java",
        "org.python", "org.nodejs", "org.swift", "com.cleanmymac", "dev.alex.cleananalog",
    ]

    /// Last bundle ID components that say nothing about the app ("us.zoom.xos" -> use "zoom").
    static let genericComponents: Set<String> = [
        "client", "desktop", "app", "mac", "macos", "osx", "xos", "main", "helper", "agent", "launcher", "installer",
        "updater", "update", "plist", "shared", "service", "daemon", "gui", "application", "release", "stable", "pro", "lite",
    ]

    public init(
        fileSystem: FileSystem,
        roots: [LeftoverSearchRoot] = OrphanFinder.userRoots,
        locator: BundleLocating? = nil,
        readData: (@Sendable (URL) -> Data?)? = nil,
        now: Date = Date(),
        recentDays: Double = 7
    ) {
        self.fileSystem = fileSystem
        self.roots = roots
        self.locator = locator
        self.readData = readData
        self.now = now
        self.recentDays = recentDays
    }

    /// Removal policy: only items strictly inside the searched roots, plus the user's exclusions.
    public func removalPolicy(exclusions: [String] = []) -> SafetyPolicy {
        SafetyPolicy(home: fileSystem.homeDirectory.path, allowedRoots: roots.map(\.path), userExclusions: exclusions)
    }

    // MARK: Scan

    struct Candidate {
        let entry: LeftoverIndex.Entry
        /// Bundle ID shape without prefixes and extensions, original case. nil for plain names.
        let bundleID: String?
        /// Launch agent whose program is missing.
        var brokenAgent = false

        var groupID: String? { bundleID?.lowercased() }
    }

    public func find(installedApps: [InstalledApp]) -> OrphanScanResult {
        let index = LeftoverIndex.build(roots: roots, fileSystem: fileSystem)
        let unowned = LeftoverMatcher(apps: installedApps).assign(index).unowned
        return OrphanScanResult(groups: group(unowned, installedApps: installedApps), inaccessible: index.inaccessible, finishedAt: now)
    }

    func group(_ entries: [LeftoverIndex.Entry], installedApps: [InstalledApp]) -> [OrphanGroup] {
        // Words and vendors of installed apps. A plain folder named after one ("Google" while
        // Chrome is installed) may hold that app's data, so it is never offered here.
        var installedWords = Set<String>()
        var installedNameWords = Set<String>()
        var installedVendors: [String: String] = [:]
        for app in installedApps {
            for name in [app.name] + app.alternateNames { installedNameWords.formUnion(Self.words(of: name)) }
            installedWords.formUnion(installedNameWords)
            let parts = app.bundleID.lowercased().split(separator: ".")
            if parts.count >= 3 {
                installedWords.insert(String(parts[1]))
                installedVendors[parts.prefix(2).joined(separator: "."), default: app.name] = app.name
            }
        }

        var byKey: [String: [Candidate]] = [:]
        var plain: [Candidate] = []
        for entry in entries {
            guard let candidate = classify(entry) else { continue }
            if let id = candidate.groupID {
                byKey[Self.groupKey(of: id), default: []].append(candidate)
            } else if Self.words(of: entry.name).isDisjoint(with: installedWords) {
                plain.append(candidate)
            }
        }

        // Plain names join a group when one of their words is the group's vendor or app word.
        let groupWords = byKey.mapValues { Self.nameWords(forKey: "", ids: $0.compactMap(\.groupID)) }
        for candidate in plain {
            let words = Self.words(of: candidate.entry.name)
            let owners = groupWords.filter { !$0.value.isDisjoint(with: words) }.map(\.key)
            if owners.count == 1, let key = owners.first {
                byKey[key]?.append(candidate)
            }
        }

        return byKey.compactMap { key, candidates in
            // Named like an installed app ("com.discord.discord.ShipIt" while Discord is installed
            // as "com.hnc.Discord"): probably that app's own helper, never offered.
            guard groupWords[key, default: []].isDisjoint(with: installedNameWords) else { return nil }
            return makeGroup(key: key, candidates: candidates, sameVendorApp: installedVendors[key])
        }
        // Empty groups (nothing to free) go last, whatever their confidence.
        .sorted { ($0.totalBytes > 0 ? 1 : 0, $0.confidence, $0.totalBytes, $1.name) > ($1.totalBytes > 0 ? 1 : 0, $1.confidence, $1.totalBytes, $0.name) }
    }

    /// Bundle ID candidate or plain name, or nil when the entry is not a leftover of a removed app.
    func classify(_ entry: LeftoverIndex.Entry) -> Candidate? {
        if Self.isIgnored(LeftoverMatcher.key(of: entry.name)) { return nil }

        if entry.root.location == .launchAgents {
            // A launch agent is a leftover only when its program is gone.
            guard entry.name.lowercased().hasSuffix(".plist"), let program = agentProgram(entry.url),
                  program.hasPrefix("/"), !fileSystem.exists(URL(fileURLWithPath: program)) else { return nil }
            let id = Self.bundleID(fromName: entry.name) ?? String(entry.name.dropLast(6))
            if Self.isIgnored(id.lowercased()) || isInstalledElsewhere(id) { return nil }
            return Candidate(entry: entry, bundleID: id, brokenAgent: true)
        }

        if let id = Self.bundleID(fromName: entry.name) {
            if Self.isIgnored(id.lowercased()) || isInstalledElsewhere(id) { return nil }
            return Candidate(entry: entry, bundleID: id)
        }
        // Plain names: only folders and files with a real word in them.
        return Self.words(of: entry.name).isEmpty ? nil : Candidate(entry: entry, bundleID: nil)
    }

    func agentProgram(_ url: URL) -> String? {
        guard let data = readData?(url), let plist = try? LaunchdPlist.parse(data) else { return nil }
        return plist.executablePath
    }

    func isInstalledElsewhere(_ id: String) -> Bool {
        guard let locator else { return false }
        // "com.x.app.helper" belongs to "com.x.app" too.
        let parts = id.split(separator: ".")
        guard parts.count >= 3 else { return locator.isInstalled(bundleID: id) }
        for length in stride(from: parts.count, through: 3, by: -1) where locator.isInstalled(bundleID: parts.prefix(length).joined(separator: ".")) {
            return true
        }
        return false
    }

    struct Measured {
        let candidate: Candidate
        let info: FileInfo
        let size: Int64
        let modified: Date?
    }

    func makeGroup(key: String, candidates: [Candidate], sameVendorApp: String?) -> OrphanGroup? {
        let fs = fileSystem
        let ids = Array(Set(candidates.compactMap(\.groupID))).sorted()
        guard !ids.isEmpty else { return nil }

        let measured: [Measured] = candidates.compactMap { candidate in
            let url = candidate.entry.url
            guard let info = try? fs.info(at: url) else { return nil }
            let size = (try? fs.allocatedSizeRecursive(at: url)) ?? info.allocatedSize
            return Measured(candidate: candidate, info: info, size: size,
                            modified: Self.newestModification(of: url, in: fs, fallback: info.modified))
        }
        guard !measured.isEmpty else { return nil }

        let idLocations = Set(measured.filter { $0.candidate.bundleID != nil }.map(\.candidate.entry.root.location))
        let bundleOnly: [LeftoverLocation] = [.containers, .savedState, .applicationScripts]
        var evidence: String?
        if measured.contains(where: \.candidate.brokenAgent) {
            evidence = "A launch agent whose program is gone"
        } else if let loc = bundleOnly.first(where: idLocations.contains) {
            evidence = "Has \(loc.title) data, which only an app creates"
        } else if idLocations.count >= 2 {
            evidence = ids.count == 1 ? "Same bundle ID in \(idLocations.count) places" : "Bundle IDs of this developer in \(idLocations.count) places"
        }
        let newest = measured.compactMap(\.modified).max()
        let recentlyUsed = newest.map { $0 > now.addingTimeInterval(-recentDays * 86_400) } ?? false

        let confidence: LeftoverConfidence
        let reason: String
        if recentlyUsed {
            confidence = .low
            reason = "Changed in the last \(Int(recentDays)) days, something may still use it"
        } else if let sameVendorApp {
            confidence = .low
            reason = "Same developer as \(sameVendorApp), which is installed. Check first"
        } else if let evidence {
            confidence = .high
            reason = evidence
        } else {
            confidence = .low
            reason = "Only one trace of this app, check first"
        }

        let items = measured.map { m in
            let c = m.candidate
            let itemReason: String
            if c.brokenAgent {
                itemReason = "Launch agent of a removed app, its program is missing"
            } else if let id = c.bundleID {
                itemReason = "No installed app has the bundle ID \(id)"
            } else {
                itemReason = "Folder name matches the removed app, check first"
            }
            return ScanItem(
                url: c.entry.url,
                sizeBytes: m.size,
                isDirectory: m.info.isDirectory && !m.info.isSymlink,
                moduleID: .leftovers,
                categoryID: "orphan.\(c.entry.root.location.rawValue)",
                risk: confidence == .high && c.bundleID != nil ? .review : .caution,
                selectedByDefault: false,
                reason: itemReason,
                lastUsed: m.modified,
                requiresAdmin: c.entry.root.requiresAdmin,
                mode: .trash
            )
        }
        .sorted { ($0.sizeBytes, $1.url.path) > ($1.sizeBytes, $0.url.path) }
        return OrphanGroup(id: key, name: Self.guessName(key: key, ids: ids, fileNames: items.map(\.url.lastPathComponent)),
                           bundleIDs: ids, confidence: confidence,
                           reason: reason, items: items)
    }

    /// The newest file modification date inside an entry, three levels deep and at most 500
    /// entries, so it stays cheap. Folder dates are ignored: only files show real use.
    static func newestModification(of url: URL, in fs: FileSystem, fallback: Date?) -> Date? {
        guard let root = try? fs.info(at: url), root.isDirectory, !root.isSymlink else { return fallback }
        var newest: Date?
        var visited = 0
        var stack: [(URL, Int)] = [(url, 0)]
        while visited < 500, let next = stack.popLast() {
            let (dir, depth) = next
            guard let children = try? fs.contentsOfDirectory(at: dir) else { continue }
            for child in children {
                visited += 1
                guard let info = try? fs.info(at: child) else { continue }
                if info.isDirectory && !info.isSymlink {
                    if depth < 2 { stack.append((child, depth + 1)) }
                } else if let m = info.modified, newest.map({ m > $0 }) ?? true {
                    newest = m
                }
            }
        }
        return newest ?? fallback
    }

    // MARK: Names

    /// "group.com.x.app" -> "com.x.app", "ABCDE12345.com.x.app" -> "com.x.app",
    /// "com.x.app.3F2A1B7C-...-55AA.plist" (ByHost) -> "com.x.app". Original case.
    /// nil when the name is not shaped like a bundle ID.
    static func bundleID(fromName name: String) -> String? {
        var id = name
        for suffix in [".savedState", ".binarycookies", ".plist"] where id.lowercased().hasSuffix(suffix.lowercased()) {
            id = String(id.dropLast(suffix.count))
            break
        }
        if case let (_, rest)? = LeftoverMatcher.splitTeamPrefix(id) { id = rest }
        if id.lowercased().hasPrefix("group.") { id = String(id.dropFirst(6)) }
        var parts = id.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        if let last = parts.last, isHostSuffix(last) { parts.removeLast() }
        guard parts.count >= 3, parts.allSatisfy({ !$0.isEmpty && !$0.contains(" ") }) else { return nil }
        let tld = parts[0]
        guard (2...6).contains(tld.count), tld.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        return parts.joined(separator: ".")
    }

    /// ByHost plists end in a hardware UUID or a 12-digit MAC address.
    static func isHostSuffix(_ part: String) -> Bool {
        let hex = part.filter { $0 != "-" }
        guard hex.allSatisfy(\.isHexDigit) else { return false }
        return (part.count == 36 && hex.count == 32) || (part.count == 12 && hex.count == 12)
    }

    static func isIgnored(_ key: String) -> Bool {
        let k = key.hasPrefix("group.") ? String(key.dropFirst(6)) : key
        if k.contains("com.apple.") || k.hasPrefix("systemgroup.") { return true }
        return ignoredPrefixes.contains { k == $0 || k.hasPrefix($0 + ".") }
    }

    /// Vendor ("us.zoom") unless the vendor is shared by unrelated developers ("com.github.x.y").
    static func groupKey(of id: String) -> String {
        let parts = id.split(separator: ".")
        let vendor = parts.prefix(2).joined(separator: ".")
        if LeftoverMatcher.sharedVendors.contains(vendor) { return parts.prefix(3).joined(separator: ".") }
        return vendor
    }

    /// Words that identify the group: the vendor word and each ID's app word.
    static func nameWords(forKey key: String, ids: [String]) -> Set<String> {
        var words = Set<String>()
        for id in ids {
            let parts = id.lowercased().split(separator: ".").map(String.init)
            if parts.count >= 2 { words.insert(strippedDigits(parts[1])) }
            if parts.count >= 3 { words.insert(strippedDigits(parts[2])) }
        }
        return words.filter { $0.count >= 4 && !genericComponents.contains($0) && !LeftoverMatcher.genericNames.contains($0) }
    }

    /// Lowercased alphanumeric words of a file name, 4+ letters, generic ones removed.
    static func words(of name: String) -> Set<String> {
        let key = LeftoverMatcher.key(of: name)
        let words = key.split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map { strippedDigits(String($0)) }
        return Set(words.filter { $0.count >= 4 && !genericComponents.contains($0) && !LeftoverMatcher.genericNames.contains($0) })
    }

    static func strippedDigits(_ s: String) -> String {
        var t = s
        while let last = t.last, last.isNumber { t.removeLast() }
        return t.isEmpty ? s : t
    }

    /// "us.zoom.xos" -> "Zoom", "com.bohemiancoding.sketch3" -> "Sketch", "com.spotify.client" -> "Spotify".
    /// `fileNames` are the leftovers' own names: IDs are compared in lowercase, but a folder
    /// called "com.github.GitHubClient" still knows how the app spelled itself.
    static func guessName(key: String, ids: [String], fileNames: [String] = []) -> String {
        let keyParts = key.split(separator: ".").map(String.init)
        let vendor = keyParts.count >= 2 ? keyParts[1] : key
        // One app word shared by all IDs in the group wins over the vendor.
        let appWords = Set(ids.compactMap { id -> String? in
            let parts = id.split(separator: ".").map(String.init)
            guard parts.count >= 3 else { return nil }
            let word = strippedDigits(parts[2])
            return genericComponents.contains(word) || word.count < 3 ? nil : word
        })
        let word = appWords.count == 1 ? appWords.first! : vendor
        // A short or generic word ("aiv", "storage") would read like a made-up app name: show the ID.
        if word.count < 4 || LeftoverMatcher.genericNames.contains(word.lowercased()) {
            return ids.count == 1 ? ids[0] : key
        }
        let spelled = fileNames.lazy.flatMap { $0.split(separator: ".").map(String.init) }
            .first { $0.lowercased() == word.lowercased() && $0 != $0.lowercased() }
        return displayWord(spelled ?? word)
    }

    /// "sketch" -> "Sketch"; a word that carries its own capitals ("GitHubClient", "iTerm") stays as spelled.
    static func displayWord(_ word: String) -> String {
        word.dropFirst().contains(where: \.isUppercase) ? word : word.prefix(1).uppercased() + word.dropFirst()
    }
}
