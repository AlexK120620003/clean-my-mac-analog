import Foundation

/// Parses `brew info --cask --json=v2 --installed`. Only the fields the uninstaller needs.
///
/// Shape (Homebrew 4.x):
/// ```json
/// {"casks": [{"token": "visual-studio-code", "installed": "1.106.0",
///   "artifacts": [{"app": ["Visual Studio Code.app"]},
///                 {"zap": [{"trash": ["~/Library/Caches/com.microsoft.VSCode", "..."]}]}]}]}
/// ```
/// An `app` artifact can rename the bundle: `["Foo.app", {"target": "Bar.app"}]` installs "Bar.app".
public enum HomebrewCaskParser {
    public static func parse(_ data: Data) throws -> [HomebrewCask] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let casks = root["casks"] as? [[String: Any]] else {
            return []
        }
        return casks.compactMap(parseCask)
    }

    static func parseCask(_ cask: [String: Any]) -> HomebrewCask? {
        guard let token = cask["token"] as? String, isValidToken(token) else { return nil }
        var apps: [String] = []
        var zap: [String] = []
        for artifact in cask["artifacts"] as? [Any] ?? [] {
            guard let dict = artifact as? [String: Any] else { continue }
            if let app = dict["app"] as? [Any] {
                for element in app {
                    if let name = element as? String {
                        apps.append((name as NSString).lastPathComponent)
                    } else if let options = element as? [String: Any], let target = options["target"] as? String, !apps.isEmpty {
                        apps[apps.count - 1] = (target as NSString).lastPathComponent
                    }
                }
            }
            if let stanzas = dict["zap"] as? [Any] {
                for case let stanza as [String: Any] in stanzas {
                    for key in ["trash", "delete", "rmdir"] {
                        zap.append(contentsOf: strings(stanza[key]))
                    }
                }
            }
        }
        return HomebrewCask(token: token, installedVersion: cask["installed"] as? String, appNames: apps, zapPaths: zap)
    }

    /// Cask tokens are lowercase names with digits, dashes and a few separators. Anything else is
    /// rejected before it gets anywhere near a Process argument list.
    public static func isValidToken(_ token: String) -> Bool {
        guard !token.isEmpty, token.count <= 100, !token.hasPrefix("-") else { return false }
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-_.@+/")
        return token.allSatisfy { allowed.contains($0) }
    }

    private static func strings(_ value: Any?) -> [String] {
        if let s = value as? String { return [s] }
        if let a = value as? [Any] { return a.compactMap { $0 as? String } }
        return []
    }
}
