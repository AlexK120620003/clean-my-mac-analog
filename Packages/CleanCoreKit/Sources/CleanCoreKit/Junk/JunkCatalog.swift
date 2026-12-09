import Foundation

/// One row in the System Junk category column: all items of the rules sharing a display group.
public struct JunkGroup: Identifiable, Sendable, Equatable {
    /// The display group name, e.g. "Xcode".
    public let id: String
    public let title: String
    public let symbol: String
    /// Shown under the group title in the detail column.
    public let reason: String
    /// The highest risk among the items: a conservative badge for the whole group.
    public let risk: Risk
    public let requiresAdmin: Bool
    public var items: [ScanItem]

    public init(id: String, title: String, symbol: String, reason: String, risk: Risk, requiresAdmin: Bool, items: [ScanItem]) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.reason = reason
        self.risk = risk
        self.requiresAdmin = requiresAdmin
        self.items = items
    }

    public var size: Int64 { items.reduce(0) { $0 + $1.sizeBytes } }
}

/// Presentation logic for System Junk that does not need AppKit: grouping, names and
/// permission summaries. Lives in the core so it is tested on Linux.
public enum JunkCatalog {
    /// Group descriptions where the first rule's reason would be too narrow.
    public static let groupSummaries: [String: String] = [
        "Logs": "Diagnostic logs and crash reports. Only useful when reporting a bug.",
        "Xcode": "Build output, simulators and their caches, device symbols and archives. Build output and caches come back on their own, simulators and archives do not.",
        "Developer Caches": "Package manager and build tool caches. Tools download or rebuild them when needed.",
        "iOS Backups": "Local iPhone and iPad backups and downloaded firmware. Backups are often tens of gigabytes.",
        "System Caches & Logs": "Caches and logs shared by all users. Removing them needs your admin password.",
        "Trash Bins": "Items you already moved to the Trash, on this Mac and on connected drives. Emptying is permanent.",
    ]

    /// Groups scan items by the rules' display group, in rule order. Empty groups are dropped,
    /// items inside a group are sorted by size.
    public static func group(_ items: [ScanItem], rules: [CleanupRule]) -> [JunkGroup] {
        let rulesByID = Dictionary(rules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var order: [String] = []
        var firstRule: [String: CleanupRule] = [:]
        for rule in rules where rule.module == .junk {
            let key = rule.displayGroup
            if firstRule[key] == nil {
                order.append(key)
                firstRule[key] = rule
            }
        }
        var buckets: [String: [ScanItem]] = [:]
        for item in items {
            guard let rule = rulesByID[item.categoryID] else { continue }
            buckets[rule.displayGroup, default: []].append(item)
        }
        return order.compactMap { key in
            guard let rule = firstRule[key], let groupItems = buckets[key], !groupItems.isEmpty else { return nil }
            return JunkGroup(
                id: key,
                title: key,
                symbol: rule.symbol ?? "folder",
                reason: groupSummaries[key] ?? rule.reason,
                risk: groupItems.map(\.risk).max() ?? rule.risk,
                requiresAdmin: groupItems.contains(where: \.requiresAdmin),
                items: groupItems.sorted { $0.sizeBytes > $1.sizeBytes }
            )
        }
    }

    /// Human name for an item row.
    /// - Exact-path rules ("~/.npm/_cacache") show the rule title.
    /// - DerivedData folders drop Xcode's hash suffix: "CleanAnalog-gfhdkqzbx" -> "CleanAnalog".
    /// - iOS backups show the device name when the backup's Info.plist is readable.
    /// - Simulators show their Xcode name and OS when their device.plist is readable.
    public static func displayName(for item: ScanItem, rule: CleanupRule?, backup: IOSBackupInfo? = nil,
                                   simulator: SimulatorDeviceInfo? = nil) -> String {
        let name = item.url.lastPathComponent
        if let backup { return backup.title }
        if let simulator { return simulator.title }
        guard let rule else { return name }
        let exactPaths = rule.paths.filter { !Glob.hasWildcard($0) }
        if !exactPaths.isEmpty, !rule.paths.contains(where: Glob.hasWildcard) {
            return exactPaths.count == 1 ? rule.title : "\(rule.title) (\(PathFormat.shortParent(of: item.url)))"
        }
        if rule.id == "xcode-derived-data" { return stripDerivedDataHash(name) }
        if rule.id == JunkRules.volumeTrashRuleID, let drive = JunkRules.volumeName(ofTrashItem: item.url) {
            return "\(name) (on \(drive))"
        }
        return name
    }

    /// Xcode appends "-" and a 28-letter lowercase hash to DerivedData folders.
    public static func stripDerivedDataHash(_ name: String) -> String {
        guard let dash = name.lastIndex(of: "-") else { return name }
        let suffix = name[name.index(after: dash)...]
        let isHash = suffix.count >= 8 && suffix.unicodeScalars.allSatisfy { $0.value >= 97 && $0.value <= 122 }
        let base = name[..<dash]
        return isHash && !base.isEmpty ? String(base) : name
    }

    /// Titles of the rules whose locations could not be read, in rule order, without duplicates.
    /// Used for the Full Disk Access callout ("Trash and iOS Backups were skipped").
    public static func inaccessibleTitles(_ urls: [URL], rules: [CleanupRule], home: String) -> [String] {
        var titles: [String] = []
        for rule in rules where rule.module == .junk {
            let roots = rule.paths.map { pattern -> String in
                let expanded = SafetyPolicy.expand(pattern, home: home)
                return Glob.hasWildcard(expanded) ? SafetyPolicy.fixedPrefix(of: expanded) : expanded
            }
            let hit = urls.contains { url in
                roots.contains { SafetyPolicy.isInside(url.path, $0) || SafetyPolicy.isInside($0, url.path) }
            }
            if hit, !titles.contains(rule.title) { titles.append(rule.title) }
        }
        return titles
    }

    /// "Trash, iOS Backups and 2 other locations were skipped."
    public static func skippedSentence(_ titles: [String], shown: Int = 2) -> String? {
        guard !titles.isEmpty else { return nil }
        let head = Array(titles.prefix(shown))
        let rest = titles.count - head.count
        let list: String
        if rest > 0 {
            list = head.joined(separator: ", ") + " and \(rest) other \(rest == 1 ? "location" : "locations")"
        } else if head.count == 2 {
            list = head.joined(separator: " and ")
        } else {
            list = head[0]
        }
        return "\(list) \(titles.count == 1 ? "was" : "were") skipped."
    }
}

extension PathFormat {
    /// "~/.yarn/berry/cache" -> "berry/cache"; used to tell apart two exact paths of one rule.
    static func shortParent(of url: URL) -> String {
        let parent = url.deletingLastPathComponent().lastPathComponent
        return parent.hasPrefix(".") || parent.isEmpty ? url.lastPathComponent : "\(parent)/\(url.lastPathComponent)"
    }
}
