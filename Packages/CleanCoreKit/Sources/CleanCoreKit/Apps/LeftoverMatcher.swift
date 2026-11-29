import Foundation

/// The direct children of every leftover search root, listed once per scan.
/// Matching works on names only, so one index serves all installed apps (and WP9's orphan search).
public struct LeftoverIndex: Sendable {
    public struct Entry: Sendable, Hashable {
        public let url: URL
        public let name: String
        public let root: LeftoverSearchRoot
    }

    public var entries: [Entry]
    /// Roots we could not list (no Full Disk Access). Shown as "No access", never as "nothing found".
    public var inaccessible: [URL]

    public init(entries: [Entry], inaccessible: [URL]) {
        self.entries = entries
        self.inaccessible = inaccessible
    }

    public static func build(roots: [LeftoverSearchRoot] = LeftoverSearchRoot.standard, fileSystem fs: FileSystem) -> LeftoverIndex {
        var entries: [Entry] = []
        var inaccessible: [URL] = []
        let rootPaths = Set(roots.map { fs.expandTilde($0.path) })
        for root in roots {
            let url = URL(fileURLWithPath: fs.expandTilde(root.path), isDirectory: true)
            do {
                for child in try fs.contentsOfDirectory(at: url) {
                    let name = child.lastPathComponent
                    // Hidden files (.DS_Store, .localized) and nested roots (Preferences/ByHost) are not leftovers.
                    if name.hasPrefix(".") || rootPaths.contains(child.path) { continue }
                    entries.append(Entry(url: child, name: name, root: root))
                }
            } catch FileSystemError.permissionDenied {
                inaccessible.append(url)
            } catch {
                continue // Root does not exist on this Mac.
            }
        }
        return LeftoverIndex(entries: entries, inaccessible: inaccessible)
    }
}

/// Decides which leftovers belong to which installed app.
///
/// High confidence: the entry name is the app's bundle ID, or starts with it ("com.x.app.plist",
/// "com.x.app.helper", ByHost "com.x.app.<UUID>.plist"), or is its group container
/// ("group.com.x.app", "<TEAMID>.com.x.app"). When several installed apps match, the longest
/// bundle ID wins, so "com.x.app.pro.plist" goes to "com.x.app.pro", not to "com.x.app".
///
/// Also high: a folder in Application Support or Caches whose whole name is the app's own
/// display name ("Claude" for Claude.app), when no other installed app could claim it.
///
/// Low confidence (never pre-selected): same name as the app ("Docker Desktop" for Docker),
/// same vendor prefix ("com.docker.vmnetd" for "com.docker.docker"), or a group container of the
/// same signing team. Low matches are dropped when the entry belongs to another installed app, or
/// when it could belong to more than one app (shared vendor folders, Microsoft Office containers).
public struct LeftoverMatcher: Sendable {
    public struct Assignment: Sendable {
        /// Keyed by `InstalledApp.id`.
        public var byApp: [String: [LeftoverMatch]]
        /// Entries no installed app claims, minus Apple's own. Input for WP9 (leftovers of removed apps).
        public var unowned: [LeftoverIndex.Entry]
    }

    public let apps: [InstalledApp]
    private let byBundleID: [String: [InstalledApp]]
    private let byName: [String: [InstalledApp]]
    private let byVendor: [String: [InstalledApp]]
    private let byTeam: [String: [InstalledApp]]

    /// Words that are folder names in many apps' data and must never count as a name match.
    static let genericNames: Set<String> = [
        "app", "apps", "helper", "helpers", "update", "updater", "updates", "data", "cache", "caches", "log", "logs",
        "default", "shared", "plugin", "plugins", "electron", "launcher", "main", "java", "python", "node", "agent",
        "service", "services", "temp", "tmp", "crashreporter", "crashpad", "bin", "lib", "library", "support",
        "settings", "preferences", "config", "resources", "storage", "backup", "backups", "applet", "stub", "run",
    ]
    /// Bundle ID prefixes shared by unrelated developers: no vendor matching for these.
    static let sharedVendors: Set<String> = [
        "com.apple", "com.github", "io.github", "com.gitlab", "io.gitlab", "org.sourceforge", "net.sourceforge",
        "com.electron", "org.electron", "com.example", "com.company", "com.yourcompany", "org.python", "org.nodejs",
    ]

    public init(apps: [InstalledApp]) {
        self.apps = apps
        var byBundleID: [String: [InstalledApp]] = [:]
        var byName: [String: [InstalledApp]] = [:]
        var byVendor: [String: [InstalledApp]] = [:]
        var byTeam: [String: [InstalledApp]] = [:]
        for app in apps {
            let id = app.bundleID.lowercased()
            if id.contains(".") { byBundleID[id, default: []].append(app) }
            for name in Self.matchableNames(of: app) { byName[name, default: []].append(app) }
            if let vendor = Self.vendor(of: id) { byVendor[vendor, default: []].append(app) }
            if let team = app.teamID, !team.isEmpty { byTeam[team.uppercased(), default: []].append(app) }
        }
        self.byBundleID = byBundleID
        self.byName = byName.mapValues(Self.uniqueByBundleID)
        self.byVendor = byVendor.mapValues(Self.uniqueByBundleID)
        self.byTeam = byTeam.mapValues(Self.uniqueByBundleID)
    }

    public func assign(_ index: LeftoverIndex) -> Assignment {
        var byApp: [String: [LeftoverMatch]] = [:]
        var unowned: [LeftoverIndex.Entry] = []
        for entry in index.entries {
            let key = Self.key(of: entry.name)
            if case let (owners, reason)? = highOwners(name: entry.name, key: key) {
                for app in owners {
                    byApp[app.id, default: []].append(match(entry, .high, reason))
                }
                continue
            }
            if key.hasPrefix("com.apple.") {
                continue // Apple's own data is never a leftover of a third-party app.
            }
            if case let (owner, reason)? = lowOwner(name: entry.name, key: key) {
                if Self.isNamedAfter(owner, key: key, root: entry.root) {
                    byApp[owner.id, default: []].append(match(entry, .high, "Folder named after the app"))
                } else {
                    byApp[owner.id, default: []].append(match(entry, .low, reason))
                }
                continue
            }
            unowned.append(entry)
        }
        return Assignment(byApp: byApp, unowned: unowned)
    }

    // MARK: High confidence

    /// All installed copies of the app with the longest bundle ID the entry starts with.
    func highOwners(name: String, key: String) -> ([InstalledApp], String)? {
        var candidates: [(key: String, reason: String?)] = [(key, nil)]
        if key.hasPrefix("group.") {
            candidates.append((String(key.dropFirst(6)), "Group container"))
        }
        if case let (team, rest)? = Self.splitTeamPrefix(name) {
            candidates.append((Self.key(of: rest), "Group container of team \(team)"))
        }
        for (candidate, label) in candidates {
            let parts = candidate.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count >= 2 else { continue }
            for length in stride(from: parts.count, through: 2, by: -1) {
                let prefix = parts.prefix(length).joined(separator: ".")
                if let owners = byBundleID[prefix] {
                    let id = owners[0].bundleID
                    let reason = label.map { "\($0) for \(id)" } ?? "Matches bundle ID \(id)"
                    return (owners, reason)
                }
            }
        }
        return nil
    }

    // MARK: Low confidence

    func lowOwner(name: String, key: String) -> (InstalledApp, String)? {
        var found: [(InstalledApp, String)] = []

        // Name: whole entry name, or its first words before a space ("Docker Desktop" -> "docker").
        let lowerName = key
        var nameKeys = [lowerName]
        var searchFrom = lowerName.startIndex
        while let space = lowerName[searchFrom...].firstIndex(of: " ") {
            let prefix = String(lowerName[..<space])
            if prefix.count >= 4 { nameKeys.append(prefix) }
            searchFrom = lowerName.index(after: space)
        }
        for nameKey in nameKeys {
            if let owners = byName[nameKey] {
                found.append(contentsOf: owners.map { ($0, "Same name as the app, check first") })
            }
        }

        // Vendor: "com.docker.vmnetd" for "com.docker.docker", only when one installed app uses the prefix.
        if let vendor = Self.vendor(of: key), let owners = byVendor[vendor] {
            found.append(contentsOf: owners.map { ($0, "Same developer prefix (\(vendor)), check first") })
        }

        // Vendor group container: "group.com.docker" for "com.docker.docker".
        if key.hasPrefix("group.") {
            let stripped = String(key.dropFirst(6))
            let vendor = stripped.split(separator: ".").count == 2 && !Self.sharedVendors.contains(stripped) ? stripped : Self.vendor(of: stripped)
            if let vendor, let owners = byVendor[vendor] {
                found.append(contentsOf: owners.map { ($0, "Group container of the same developer (\(vendor)), check first") })
            }
        }

        // Team: "UBF8T346G9.Office" for an app signed by team UBF8T346G9.
        if case let (team, _)? = Self.splitTeamPrefix(name), let owners = byTeam[team] {
            found.append(contentsOf: owners.map { ($0, "Group container of the same developer (team \(team)), check first") })
        }

        // Ambiguous between apps (different bundle IDs): nobody gets it.
        let distinct = Set(found.map { $0.0.bundleID.lowercased() })
        guard distinct.count == 1, let first = found.first else { return nil }
        return first
    }

    // MARK: Helpers

    /// User locations where apps conventionally create a folder named exactly after themselves.
    static let namedFolderLocations: Set<LeftoverLocation> = [.applicationSupport, .caches]

    /// Whole-name match with the app's display name (not an alternate or executable name, not a prefix).
    static func isNamedAfter(_ app: InstalledApp, key: String, root: LeftoverSearchRoot) -> Bool {
        guard namedFolderLocations.contains(root.location), !root.requiresAdmin else { return false }
        let name = app.name.trimmingCharacters(in: .whitespaces).lowercased()
        return name.count >= 3 && !genericNames.contains(name) && key == name
    }

    private func match(_ entry: LeftoverIndex.Entry, _ confidence: LeftoverConfidence, _ reason: String) -> LeftoverMatch {
        LeftoverMatch(url: entry.url, location: entry.root.location, confidence: confidence, reason: reason,
                      requiresAdmin: entry.root.requiresAdmin)
    }

    /// Lowercased name without the extensions apps add to their bundle ID.
    static func key(of name: String) -> String {
        let lower = name.lowercased()
        for suffix in [".savedstate", ".binarycookies", ".plist"] where lower.hasSuffix(suffix) && lower.count > suffix.count {
            return String(lower.dropLast(suffix.count))
        }
        return lower
    }

    /// "UBF8T346G9.com.x" -> ("UBF8T346G9", "com.x"). Team IDs are 10 uppercase letters or digits.
    static func splitTeamPrefix(_ name: String) -> (String, String)? {
        guard let dot = name.firstIndex(of: ".") else { return nil }
        let team = name[..<dot]
        guard team.count == 10, team.allSatisfy({ ($0.isUppercase && $0.isASCII) || $0.isNumber }),
              team.contains(where: \.isLetter) else { return nil }
        let rest = name[name.index(after: dot)...]
        return rest.isEmpty ? nil : (String(team), String(rest))
    }

    /// "com.docker.docker" -> "com.docker". Needs three components so the vendor is not the whole ID.
    static func vendor(of key: String) -> String? {
        let parts = key.split(separator: ".")
        guard parts.count >= 3 else { return nil }
        let vendor = parts.prefix(2).joined(separator: ".")
        return sharedVendors.contains(vendor) ? nil : vendor
    }

    static func matchableNames(of app: InstalledApp) -> Set<String> {
        var names = Set<String>()
        for raw in [app.name] + app.alternateNames + [app.executableName].compactMap({ $0 }) {
            let name = raw.trimmingCharacters(in: .whitespaces).lowercased()
            guard name.count >= 3, !genericNames.contains(name) else { continue }
            names.insert(name)
        }
        return names
    }

    private static func uniqueByBundleID(_ apps: [InstalledApp]) -> [InstalledApp] {
        var seen = Set<String>()
        return apps.filter { seen.insert($0.bundleID.lowercased()).inserted }
    }
}
