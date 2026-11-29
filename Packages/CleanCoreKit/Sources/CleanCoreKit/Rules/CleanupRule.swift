import Foundation

/// One cleanup category described as data (see PLAN.md, section 6).
/// New categories are added to JSON without touching Swift.
public struct CleanupRule: Codable, Sendable, Identifiable, Hashable {
    public let id: String
    public let module: ModuleID
    public let title: String
    /// Optional grouping in the UI, e.g. "Developer Caches". Defaults to `title`.
    public let group: String?
    /// SF Symbol name for the category row.
    public let symbol: String?
    /// Absolute or "~"-prefixed glob patterns. Each match becomes one ScanItem.
    public let paths: [String]
    /// Child names to skip (glob), e.g. "com.apple.*".
    public let exclude: [String]?
    /// Only items not modified for at least this many days.
    public let minAgeDays: Int?
    public let risk: Risk
    public let mode: RemoveMode
    public let requiresAdmin: Bool?
    /// Bundle IDs. If any is running, the rule is skipped.
    public let skipIfRunning: [String]?
    public let reason: String

    public init(
        id: String,
        module: ModuleID = .junk,
        title: String,
        group: String? = nil,
        symbol: String? = nil,
        paths: [String],
        exclude: [String]? = nil,
        minAgeDays: Int? = nil,
        risk: Risk,
        mode: RemoveMode,
        requiresAdmin: Bool? = nil,
        skipIfRunning: [String]? = nil,
        reason: String
    ) {
        self.id = id
        self.module = module
        self.title = title
        self.group = group
        self.symbol = symbol
        self.paths = paths
        self.exclude = exclude
        self.minAgeDays = minAgeDays
        self.risk = risk
        self.mode = mode
        self.requiresAdmin = requiresAdmin
        self.skipIfRunning = skipIfRunning
        self.reason = reason
    }

    public var displayGroup: String { group ?? title }
    public var needsAdmin: Bool { requiresAdmin ?? false }
}

public struct RuleSet: Codable, Sendable {
    public let version: Int
    public let rules: [CleanupRule]

    public init(version: Int = 1, rules: [CleanupRule]) {
        self.version = version
        self.rules = rules
    }
}

public enum RuleLoaderError: Error, Equatable {
    case missingBundledRules
    case duplicateID(String)
}

public enum RuleLoader {
    public static func decode(_ data: Data) throws -> RuleSet {
        let set = try JSONDecoder().decode(RuleSet.self, from: data)
        var seen = Set<String>()
        for rule in set.rules {
            guard seen.insert(rule.id).inserted else { throw RuleLoaderError.duplicateID(rule.id) }
        }
        return set
    }

    /// Rules shipped with the app (Resources/rules/*.json).
    /// Looks next to the main bundle first so a hand-packaged .app works without Xcode.
    public static func bundled() throws -> RuleSet {
        guard let url = bundledRulesURL() else { throw RuleLoaderError.missingBundledRules }
        return try decode(Data(contentsOf: url))
    }

    public static func bundledRulesURL() -> URL? {
        let name = "junk-rules"
        let bundleName = "CleanCoreKit_CleanCoreKit.bundle"
        var candidates: [URL] = []
        if let resources = Bundle.main.resourceURL {
            candidates.append(resources.appendingPathComponent(bundleName))
        }
        candidates.append(Bundle.main.bundleURL.appendingPathComponent(bundleName))
        if let executable = Bundle.main.executableURL?.deletingLastPathComponent() {
            candidates.append(executable.appendingPathComponent(bundleName))
        }
        for bundleURL in candidates {
            if let bundle = Bundle(url: bundleURL), let url = bundle.url(forResource: name, withExtension: "json") {
                return url
            }
        }
        return Bundle.module.url(forResource: name, withExtension: "json")
    }
}
