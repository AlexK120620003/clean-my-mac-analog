import Foundation

/// Decides whether a path may be removed at all. The blocklist always wins over allowed roots.
public struct SafetyPolicy: Sendable {
    public enum Verdict: Equatable, Sendable {
        case allowed
        case blocked(String)

        public var isAllowed: Bool { self == .allowed }
    }

    /// Paths that are never removable, whatever the module. Prefix match on whole components.
    public static let systemBlocklist: [String] = [
        "/System", "/usr", "/bin", "/sbin", "/private/etc", "/private/var/db",
        "/Library/Apple", "/Applications/Utilities", "/System/Applications", "/Volumes",
    ]
    /// Exceptions inside the system blocklist.
    public static let systemAllowlist: [String] = ["/usr/local"]

    /// User content that cleanup rules must never touch. Modules working on user files
    /// (Large Files, Duplicates, Space Map) may opt in, but only with Trash mode.
    public static let userContentPaths: [String] = [
        "~/Documents", "~/Desktop", "~/Pictures", "~/Movies", "~/Music",
        "~/Library/Mobile Documents", "~/Library/Keychains", "~/Library/Mail",
        "~/Library/Messages", "~/Library/Photos",
    ]

    /// Name patterns that are never removable anywhere.
    public static let blockedNamePatterns: [String] = ["*.photoslibrary", "*.keychain", "*.keychain-db"]

    public let home: String
    /// Items strictly inside these folders may be removed (never the folder itself).
    public let allowedRoots: [String]
    /// Exact targets that may be removed themselves (wildcard-free rule paths like "~/.npm/_cacache").
    public let allowedExactPaths: [String]
    public let allowsUserContent: Bool
    public let userExclusions: [String]

    public init(
        home: String,
        allowedRoots: [String],
        allowedExactPaths: [String] = [],
        allowsUserContent: Bool = false,
        userExclusions: [String] = []
    ) {
        self.home = SafetyPolicy.trimTrailingSlash(home)
        self.allowedRoots = allowedRoots.map { SafetyPolicy.expand($0, home: home) }
        self.allowedExactPaths = allowedExactPaths.map { SafetyPolicy.expand($0, home: home) }
        self.allowsUserContent = allowsUserContent
        self.userExclusions = userExclusions.map { SafetyPolicy.expand($0, home: home) }
    }

    /// Policy for rule-driven cleanup. A pattern with a wildcard contributes its fixed prefix
    /// as a root; a pattern without one is allowed as an exact target only.
    public static func forRules(_ rules: [CleanupRule], home: String, exclusions: [String] = []) -> SafetyPolicy {
        let patterns = rules.flatMap(\.paths)
        let roots = patterns.filter { Glob.hasWildcard($0) }.map { fixedPrefix(of: $0) }
        let exact = patterns.filter { !Glob.hasWildcard($0) }
        return SafetyPolicy(home: home, allowedRoots: roots, allowedExactPaths: exact, allowsUserContent: false, userExclusions: exclusions)
    }

    public func check(_ url: URL, mode: RemoveMode) -> Verdict {
        let raw = url.path
        if raw.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) {
            return .blocked("Relative path components are not allowed")
        }
        let path = SafetyPolicy.trimTrailingSlash(raw)
        guard path.hasPrefix("/"), path != "/" else { return .blocked("Not an absolute file path") }
        if path == home { return .blocked("Home folder itself") }

        for pattern in SafetyPolicy.blockedNamePatterns where Glob.matches(url.lastPathComponent, pattern: pattern) {
            return .blocked("Protected item type (\(pattern))")
        }
        for component in path.split(separator: "/") where component.hasSuffix(".photoslibrary") {
            return .blocked("Inside a Photos library")
        }
        // The Trash on another drive is the one place under /Volumes a rule may clean.
        let isSystemAllowed = SafetyPolicy.systemAllowlist.contains { SafetyPolicy.isInside(path, $0) }
            || SafetyPolicy.isInsideVolumeTrash(path)
        if !isSystemAllowed, let hit = SafetyPolicy.systemBlocklist.first(where: { SafetyPolicy.isInside(path, $0) }) {
            return .blocked("System location \(hit)")
        }
        if let hit = userExclusions.first(where: { SafetyPolicy.isInside(path, $0) }) {
            return .blocked("Excluded in Settings (\(hit))")
        }
        let userContent = SafetyPolicy.userContentPaths.map { SafetyPolicy.expand($0, home: home) }
        if let hit = userContent.first(where: { SafetyPolicy.isInside(path, $0) || path == $0 }) {
            if !allowsUserContent { return .blocked("User content folder \(hit)") }
            if mode != .trash { return .blocked("User content can only be moved to Trash") }
            if path == hit { return .blocked("Top-level user folder") }
        }
        // Must be strictly inside an allowed root, never the root itself.
        let insideRoot = allowedRoots.contains { SafetyPolicy.isStrictlyInside(path, $0) && !SafetyPolicy.isTooShallow($0, home: home) }
        let exactTarget = allowedExactPaths.contains { $0 == path && !SafetyPolicy.isTooShallow($0, home: home) }
        guard insideRoot || exactTarget else {
            return .blocked("Outside the locations this module may clean")
        }
        return .allowed
    }

    // MARK: Helpers

    /// "/Volumes/<drive>/.Trashes/<uid>": the per-user Trash folder on another drive.
    public static func isVolumeTrashFolder(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        // ["", "Volumes", drive, ".Trashes", uid]
        guard parts.count == 5, parts[0].isEmpty, parts[1] == "Volumes", parts[3] == ".Trashes" else { return false }
        let drive = parts[2]
        guard !drive.isEmpty, drive != ".", drive != ".." else { return false }
        return !parts[4].isEmpty && parts[4].allSatisfy(\.isASCII) && parts[4].allSatisfy(\.isNumber)
    }

    /// Strictly inside a drive Trash folder (an item in it, never the folder itself).
    static func isInsideVolumeTrash(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count > 5 else { return false }
        return isVolumeTrashFolder(parts.prefix(5).joined(separator: "/"))
    }

    /// "~/Library/Caches/*" -> "/Users/x/Library/Caches"; "~/.npm/_cacache" -> "/Users/x/.npm/_cacache".
    public static func fixedPrefix(of pattern: String) -> String {
        var parts: [Substring] = []
        for part in pattern.split(separator: "/", omittingEmptySubsequences: false) {
            if Glob.hasWildcard(String(part)) { break }
            parts.append(part)
        }
        let joined = parts.joined(separator: "/")
        return joined.isEmpty ? "/" : joined
    }

    static func expand(_ path: String, home: String) -> String {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + path.dropFirst(1) }
        return trimTrailingSlash(path)
    }

    static func trimTrailingSlash(_ path: String) -> String {
        var p = path
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        return p
    }

    static func isInside(_ path: String, _ root: String) -> Bool {
        path == root || path.hasPrefix(root == "/" ? "/" : root + "/")
    }

    static func isStrictlyInside(_ path: String, _ root: String) -> Bool {
        path != root && isInside(path, root)
    }

    /// Roots like "/", "~" or "~/Library" are far too broad to clean inside of.
    static func isTooShallow(_ root: String, home: String) -> Bool {
        let depth = root.split(separator: "/").count
        if root == home || isInside(home, root) { return true }
        if isInside(root, home) { return depth < home.split(separator: "/").count + 1 || root == home + "/Library" }
        // "/Applications" is the one shallow root we allow (Uninstaller removes bundles inside it).
        return depth < 2 && root != "/Applications"
    }
}
