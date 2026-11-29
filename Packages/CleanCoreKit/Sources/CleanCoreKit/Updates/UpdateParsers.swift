import Foundation

/// A cask `brew outdated --cask --greedy --json=v2` reports.
public struct HomebrewOutdatedCask: Sendable, Hashable {
    public let token: String
    /// What Homebrew thinks is installed. Stale when the app updated itself.
    public let installedVersions: [String]
    public let currentVersion: String

    public init(token: String, installedVersions: [String], currentVersion: String) {
        self.token = token
        self.installedVersions = installedVersions
        self.currentVersion = currentVersion
    }
}

/// `brew outdated --cask --greedy --json=v2`:
/// ```json
/// {"formulae": [], "casks": [{"name": "visual-studio-code", "installed_versions": ["1.106.0"],
///   "current_version": "1.107.1"}]}
/// ```
/// Older Homebrew printed `installed_versions` as a single string; both are accepted.
public enum HomebrewOutdatedParser {
    public enum ParseError: Error, Equatable {
        case noJSON
    }

    /// `output` is stdout and stderr together, so warnings around the JSON are cut off first.
    public static func parse(_ output: String) throws -> [HomebrewOutdatedCask] {
        guard let start = output.firstIndex(of: "{"), let end = output.lastIndex(of: "}"), start < end else {
            throw ParseError.noJSON
        }
        return try parse(Data(output[start...end].utf8))
    }

    public static func parse(_ data: Data) throws -> [HomebrewOutdatedCask] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return (root["casks"] as? [[String: Any]] ?? []).compactMap { cask in
            guard let token = (cask["name"] as? String) ?? (cask["token"] as? String), HomebrewCaskParser.isValidToken(token),
                  let current = cask["current_version"] as? String else { return nil }
            let installed: [String]
            if let list = cask["installed_versions"] as? [String] {
                installed = list
            } else if let single = cask["installed_versions"] as? String {
                installed = [single]
            } else {
                installed = []
            }
            return HomebrewOutdatedCask(token: token, installedVersions: installed, currentVersion: current)
        }
    }
}

/// One line of `mas outdated`: "497799835 Xcode (15.0 -> 15.1)". Newer mas versions pad the ID.
public struct MasOutdatedApp: Sendable, Hashable {
    public let appID: Int
    public let name: String
    public let installedVersion: String
    public let availableVersion: String

    public init(appID: Int, name: String, installedVersion: String, availableVersion: String) {
        self.appID = appID
        self.name = name
        self.installedVersion = installedVersion
        self.availableVersion = availableVersion
    }
}

public enum MasOutdatedParser {
    public static func parse(_ output: String) -> [MasOutdatedApp] {
        output.split(whereSeparator: \.isNewline).compactMap { parseLine(String($0)) }
    }

    static func parseLine(_ raw: String) -> MasOutdatedApp? {
        let line = raw.trimmingCharacters(in: .whitespaces)
        guard let space = line.firstIndex(where: \.isWhitespace), let id = Int(line[..<space]), id > 0,
              line.hasSuffix(")"), let open = line.lastIndex(of: "(") else { return nil }
        let name = line[space..<open].trimmingCharacters(in: .whitespaces)
        let versions = line[line.index(after: open)..<line.index(before: line.endIndex)]
        let parts = versions.components(separatedBy: "->").map { $0.trimmingCharacters(in: .whitespaces) }
        guard !name.isEmpty, parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return MasOutdatedApp(appID: id, name: name, installedVersion: parts[0], availableVersion: parts[1])
    }
}

/// The App Store's public lookup API, used for App Store apps when `mas` is not installed.
/// `https://itunes.apple.com/lookup?bundleId=<id>&country=<cc>&entity=macSoftware`
public struct AppStoreLookupResult: Sendable, Hashable {
    public let bundleID: String
    public let version: String
    public let trackID: Int?
    public let releaseNotes: String?
    public let pageURL: URL?
    /// "14.0". The update is hidden when this Mac runs an older system.
    public let minimumOSVersion: String?
}

public enum AppStoreLookup {
    public static func url(bundleID: String, country: String?) -> URL? {
        var components = URLComponents(string: "https://itunes.apple.com/lookup")
        var items = [URLQueryItem(name: "bundleId", value: bundleID), URLQueryItem(name: "entity", value: "macSoftware")]
        if let country, country.count == 2, country.allSatisfy(\.isLetter) {
            items.append(URLQueryItem(name: "country", value: country.lowercased()))
        }
        components?.queryItems = items
        return components?.url
    }

    public static func parse(_ data: Data) -> [AppStoreLookupResult] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let results = root["results"] as? [[String: Any]] else { return [] }
        return results.compactMap { r in
            guard let bundleID = r["bundleId"] as? String, let version = r["version"] as? String else { return nil }
            let notes = (r["releaseNotes"] as? String).flatMap { AppcastParser.plainText(fromHTML: $0) }
            return AppStoreLookupResult(bundleID: bundleID, version: version, trackID: r["trackId"] as? Int,
                                        releaseNotes: notes, pageURL: AppcastParser.webURL(r["trackViewUrl"] as? String),
                                        minimumOSVersion: r["minimumOsVersion"] as? String)
        }
    }
}
