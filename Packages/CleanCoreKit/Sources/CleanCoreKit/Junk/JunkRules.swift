import Foundation

/// Junk rules with machine-specific placeholders filled in.
///
/// Rule paths may use `$NAME` placeholders (for example `$TMPDIR/*`). They are resolved once,
/// before scanning, so `RuleScanner` and `SafetyPolicy.forRules` only ever see concrete paths.
/// A pattern whose placeholder has no value is dropped, never guessed.
public enum JunkRules {
    /// Rules of the junk module from the app bundle, with placeholders resolved.
    public static func bundled(variables: [String: String] = liveVariables()) throws -> [CleanupRule] {
        resolve(try RuleLoader.bundled().rules, variables: variables)
    }

    /// Values for the current process. `$TMPDIR` is the per-user temp folder
    /// (`/private/var/folders/.../T` on macOS), with symlinks resolved.
    public static func liveVariables() -> [String: String] {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).resolvingSymlinksInPath().path
        return ["TMPDIR": tmp]
    }

    public static func resolve(_ rules: [CleanupRule], variables: [String: String]) -> [CleanupRule] {
        rules.compactMap { rule in
            let paths = rule.paths.compactMap { resolve(pattern: $0, variables: variables) }
            guard !paths.isEmpty else { return nil }
            // Caches and logs of AI tools belong to AI Clutter: listing them here too would
            // count the same folders twice.
            let owned = paths.flatMap { pattern -> [String] in
                pattern.hasSuffix("/*") ? AIClutterCatalog.ownedNames(in: String(pattern.dropLast(2))) : []
            }
            let exclude = owned.isEmpty ? rule.exclude : (rule.exclude ?? []) + owned.filter { !(rule.exclude ?? []).contains($0) }
            if paths == rule.paths, owned.isEmpty { return rule }
            return CleanupRule(
                id: rule.id, module: rule.module, title: rule.title, group: rule.group, symbol: rule.symbol,
                paths: paths, exclude: exclude, minAgeDays: rule.minAgeDays, risk: rule.risk, mode: rule.mode,
                requiresAdmin: rule.requiresAdmin, skipIfRunning: rule.skipIfRunning, reason: rule.reason
            )
        }
    }

    /// Replaces a leading `$NAME` with its value. Returns nil when the value is missing,
    /// is not an absolute path, or is too shallow to clean inside of (like "/" or "/tmp").
    public static func resolve(pattern: String, variables: [String: String]) -> String? {
        guard pattern.hasPrefix("$") else { return pattern }
        let body = pattern.dropFirst()
        let name = String(body.prefix { $0 != "/" })
        let rest = body.dropFirst(name.count)
        guard var value = variables[name], value.hasPrefix("/") else { return nil }
        while value.count > 1, value.hasSuffix("/") { value.removeLast() }
        guard value.split(separator: "/").count >= 3 else { return nil }
        return value + rest
    }

    // MARK: Trash on other drives

    public static let volumeTrashRuleID = "volume-trash"

    /// Rule for the per-user Trash folders on other drives (`/Volumes/<drive>/.Trashes/<uid>`).
    /// Built in code rather than JSON because its paths depend on which drives are mounted now.
    /// Folders that do not have that exact shape are ignored; nil when none is left.
    public static func volumeTrashRule(trashFolders: [String]) -> CleanupRule? {
        let folders = trashFolders
            .map { path -> String in
                var p = path
                while p.count > 1, p.hasSuffix("/") { p.removeLast() }
                return p
            }
            .filter(SafetyPolicy.isVolumeTrashFolder)
        guard !folders.isEmpty else { return nil }
        return CleanupRule(
            id: volumeTrashRuleID,
            module: .junk,
            title: "Trash on other drives",
            group: "Trash Bins",
            symbol: "externaldrive",
            paths: Array(Set(folders)).sorted().map { $0 + "/*" },
            risk: .review,
            mode: .delete,
            reason: "Already in the Trash on a connected drive. Emptying is permanent."
        )
    }

    /// Bundled rules plus the Trash rule for the given drive Trash folders.
    public static func withVolumeTrashes(_ rules: [CleanupRule], trashFolders: [String]) -> [CleanupRule] {
        guard let extra = volumeTrashRule(trashFolders: trashFolders) else { return rules }
        return rules.filter { $0.id != volumeTrashRuleID } + [extra]
    }

    /// "/Volumes/Backup/.Trashes/501" -> "Backup".
    public static func volumeName(ofTrashItem url: URL) -> String? {
        let parts = url.path.split(separator: "/")
        guard parts.count >= 3, parts[0] == "Volumes", parts[2] == ".Trashes" else { return nil }
        return String(parts[1])
    }
}
