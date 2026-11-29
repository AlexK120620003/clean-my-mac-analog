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
            if paths == rule.paths { return rule }
            return CleanupRule(
                id: rule.id, module: rule.module, title: rule.title, group: rule.group, symbol: rule.symbol,
                paths: paths, exclude: rule.exclude, minAgeDays: rule.minAgeDays, risk: rule.risk, mode: rule.mode,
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
}
