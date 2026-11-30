import Foundation

// Browser Care: installed extensions, read from the browsers' own files (read-only).

/// One installed extension, theme or app in one browser profile.
public struct BrowserExtension: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable {
        case addOn, theme, app
    }

    public let browserID: String
    public let profile: String
    /// The browser's own id ("cjpalhdlnbpafiamejdnhcphjbkeiagm", "uBlock0@raymondhill.net").
    public let extensionID: String
    public let name: String
    public let version: String?
    public let kind: Kind
    /// nil when the browser does not say (Safari keeps it in protected settings).
    public let isEnabled: Bool?
    /// Can read and change every website the user visits.
    public let hasAllSitesAccess: Bool
    /// Folder (Chromium, Safari app extension) or .xpi file (Firefox).
    public let url: URL?
    public let sizeBytes: Int64
    /// Safari: the app that ships the extension.
    public let containingApp: String?

    public init(browserID: String, profile: String, extensionID: String, name: String, version: String?, kind: Kind,
                isEnabled: Bool?, hasAllSitesAccess: Bool, url: URL?, sizeBytes: Int64, containingApp: String? = nil) {
        self.browserID = browserID
        self.profile = profile
        self.extensionID = extensionID
        self.name = name
        self.version = version
        self.kind = kind
        self.isEnabled = isEnabled
        self.hasAllSitesAccess = hasAllSitesAccess
        self.url = url
        self.sizeBytes = sizeBytes
        self.containingApp = containingApp
    }

    public var id: String { "\(browserID)/\(profile)/\(extensionID)" }
}

/// Reads Chromium `Extensions/<id>/<version>/manifest.json` plus the enabled state from the
/// profile's preferences, and Firefox `extensions.json`. Nothing is changed.
public struct BrowserExtensionReader: Sendable {
    public let locator: BrowserLocator

    public init(locator: BrowserLocator) {
        self.locator = locator
    }

    private var fileSystem: FileSystem { locator.fileSystem }

    /// Every extension of one browser, all profiles. Safari is read by `SafariExtensionList`.
    public func extensions(for browser: BrowserDefinition) -> [BrowserExtension] {
        let root = URL(fileURLWithPath: fileSystem.expandTilde(browser.supportPath))
        switch browser.engine {
        case .chromium:
            return locator.chromiumProfiles(root).flatMap { chromium(browser, profile: $0.1, folder: $0.0) }
        case .firefox:
            return locator.firefoxProfiles(root).flatMap { firefox(browser, profile: $0.1, folder: $0.0) }
        case .safari:
            return []
        }
    }

    // MARK: Chromium

    func chromium(_ browser: BrowserDefinition, profile: URL, folder: String) -> [BrowserExtension] {
        let extensionsRoot = profile.appendingPathComponent("Extensions")
        guard let ids = try? fileSystem.contentsOfDirectory(at: extensionsRoot) else { return [] }
        let settings = chromiumSettings(profile)
        var result: [BrowserExtension] = []
        for idFolder in ids {
            let id = idFolder.lastPathComponent
            guard id != "Temp", !id.hasPrefix("."), (try? fileSystem.info(at: idFolder))?.isDirectory == true else { continue }
            // Old versions linger until the browser restarts; the newest folder is the live one.
            let versions = ((try? fileSystem.contentsOfDirectory(at: idFolder)) ?? [])
                .filter { (try? fileSystem.info(at: $0))?.isDirectory == true }
                .sorted { Self.versionLess($0.lastPathComponent, $1.lastPathComponent) }
            guard let versionFolder = versions.last,
                  let manifest = json(versionFolder.appendingPathComponent("manifest.json")) else { continue }
            let setting = settings[id] as? [String: Any]
            let name = Self.localized(manifest["name"] as? String ?? id, folder: versionFolder, manifest: manifest, read: locator.reader.contents(of:))
            let kind: BrowserExtension.Kind = manifest["theme"] != nil ? .theme : manifest["app"] != nil ? .app : .addOn
            let size = (try? fileSystem.allocatedSizeRecursive(at: idFolder)) ?? 0
            result.append(BrowserExtension(
                browserID: browser.id, profile: folder, extensionID: id, name: name,
                version: manifest["version"] as? String ?? versionFolder.lastPathComponent.split(separator: "_").first.map(String.init),
                kind: kind, isEnabled: setting.flatMap(Self.chromiumEnabled), hasAllSitesAccess: Self.hasAllSitesAccess(manifest),
                url: idFolder, sizeBytes: size
            ))
        }
        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// `extensions.settings` from "Secure Preferences" (current Chrome) merged over "Preferences" (older, other browsers).
    private func chromiumSettings(_ profile: URL) -> [String: Any] {
        var merged: [String: Any] = [:]
        for file in ["Preferences", "Secure Preferences"] {
            guard let prefs = json(profile.appendingPathComponent(file)),
                  let settings = (prefs["extensions"] as? [String: Any])?["settings"] as? [String: Any] else { continue }
            for (id, value) in settings {
                guard let new = value as? [String: Any] else { continue }
                var combined = merged[id] as? [String: Any] ?? [:]
                combined.merge(new) { _, latest in latest }
                merged[id] = combined
            }
        }
        return merged
    }

    /// `state` 0/1 in older versions; `disable_reasons` (number or list) in newer ones.
    static func chromiumEnabled(_ setting: [String: Any]) -> Bool? {
        if let reasons = setting["disable_reasons"] {
            if let list = reasons as? [Any] { return list.isEmpty }
            if let number = reasons as? Int { return number == 0 }
        }
        if let state = setting["state"] as? Int { return state == 1 }
        // Current Chrome leaves both out for an enabled extension it installed from the store.
        return setting["location"] != nil ? true : nil
    }

    /// Host patterns that match every site.
    static let allSitesPatterns: Set<String> = ["<all_urls>", "*://*/*", "http://*/*", "https://*/*", "*://*/", "file:///*"]

    static func hasAllSitesAccess(_ manifest: [String: Any]) -> Bool {
        var patterns: [String] = []
        patterns += manifest["permissions"] as? [String] ?? []
        patterns += manifest["host_permissions"] as? [String] ?? []
        for script in manifest["content_scripts"] as? [[String: Any]] ?? [] {
            patterns += script["matches"] as? [String] ?? []
        }
        return patterns.contains { allSitesPatterns.contains($0) || $0.hasPrefix("*://*/") || $0.hasPrefix("https://*/") || $0.hasPrefix("http://*/") }
    }

    /// "__MSG_appName__" -> the message from `_locales/<default_locale>/messages.json` (English as fallback).
    static func localized(_ value: String, folder: URL, manifest: [String: Any], read: (URL) -> Data?) -> String {
        guard value.hasPrefix("__MSG_"), value.hasSuffix("__"), value.count > 8 else { return value }
        let key = String(value.dropFirst(6).dropLast(2)).lowercased()
        var locales: [String] = []
        if let preferred = manifest["default_locale"] as? String { locales.append(preferred) }
        locales += ["en", "en_US", "en_GB"]
        for locale in locales {
            let file = folder.appendingPathComponent("_locales/\(locale)/messages.json")
            guard let data = read(file),
                  let messages = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            for (name, entry) in messages where name.lowercased() == key {
                if let message = (entry as? [String: Any])?["message"] as? String, !message.isEmpty { return message }
            }
        }
        return value
    }

    /// "1.10.2_0" after "1.9.9_0".
    static func versionLess(_ a: String, _ b: String) -> Bool {
        func parts(_ s: String) -> [Int] { s.split(whereSeparator: { $0 == "." || $0 == "_" }).map { Int($0) ?? 0 } }
        let pa = parts(a), pb = parts(b)
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x < y }
        }
        return a < b
    }

    // MARK: Firefox

    func firefox(_ browser: BrowserDefinition, profile: URL, folder: String) -> [BrowserExtension] {
        guard let root = json(profile.appendingPathComponent("extensions.json")),
              let addons = root["addons"] as? [[String: Any]] else { return [] }
        var result: [BrowserExtension] = []
        for addon in addons {
            // Built-in and system add-ons ship with Firefox; only the user's own are listed.
            guard addon["location"] as? String == "app-profile", let id = addon["id"] as? String else { continue }
            let type = addon["type"] as? String ?? "extension"
            guard type == "extension" || type == "theme" else { continue }
            let locale = addon["defaultLocale"] as? [String: Any]
            let name = locale?["name"] as? String ?? id
            let path = (addon["path"] as? String).map { URL(fileURLWithPath: $0) }
            let size = path.flatMap { url in (try? fileSystem.info(at: url)).map { $0.isDirectory ? ((try? fileSystem.allocatedSizeRecursive(at: url)) ?? $0.allocatedSize) : $0.allocatedSize } } ?? 0
            let permissions = addon["userPermissions"] as? [String: Any]
            let origins = permissions?["origins"] as? [String] ?? []
            let active = addon["active"] as? Bool
            let userDisabled = addon["userDisabled"] as? Bool
            result.append(BrowserExtension(
                browserID: browser.id, profile: BrowserLocator.firefoxDisplayName(folder), extensionID: id, name: name,
                version: addon["version"] as? String, kind: type == "theme" ? .theme : .addOn,
                isEnabled: active ?? userDisabled.map { !$0 },
                hasAllSitesAccess: Self.hasAllSitesAccess(["permissions": origins]),
                url: path, sizeBytes: size
            ))
        }
        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: Helpers

    private func json(_ url: URL) -> [String: Any]? {
        guard let data = locator.reader.contents(of: url) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}

/// Safari extensions are app extensions registered with PlugInKit. `pluginkit -mAvv -p <point>`
/// lists them; whether each one is turned on lives in Safari's protected settings, so it is not shown.
public enum SafariExtensionList {
    public static let extensionPoints = ["com.apple.Safari.web-extension", "com.apple.Safari.content-blocker", "com.apple.Safari.extension"]

    public static func arguments(for point: String) -> [String] { ["-mAvv", "-p", point] }

    /// Parses `pluginkit -mAvv` output. Each plug-in is a block that starts with
    /// "<flag>    <bundle id>(<version>)" followed by indented "Key = value" lines.
    public static func parse(_ output: String, kind: BrowserExtension.Kind = .addOn) -> [BrowserExtension] {
        var result: [BrowserExtension] = []
        var current: (id: String, version: String?, fields: [String: String])?

        func flush() {
            guard let block = current else { return }
            let path = block.fields["Path"]
            let url = path.map { URL(fileURLWithPath: $0) }
            let name = block.fields["Display Name"].flatMap { $0.isEmpty ? nil : $0 } ?? url?.deletingPathExtension().lastPathComponent ?? block.id
            result.append(BrowserExtension(
                browserID: "safari", profile: "Safari", extensionID: block.id, name: name, version: block.version,
                kind: kind, isEnabled: nil, hasAllSitesAccess: false, url: url, sizeBytes: 0,
                containingApp: block.fields["Parent Name"] ?? path.flatMap(containingApp)
            ))
            current = nil
        }

        for raw in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if let eq = trimmed.range(of: " = "), current != nil, line.hasPrefix("\t") || line.hasPrefix("     ") {
                let key = String(trimmed[..<eq.lowerBound]).trimmingCharacters(in: .whitespaces)
                current?.fields[key] = String(trimmed[eq.upperBound...]).trimmingCharacters(in: .whitespaces)
                continue
            }
            // Header: optional flag (+ - = ! ?) then "id(version)".
            var header = trimmed
            if let first = header.first, "+-=!?".contains(first) { header = String(header.dropFirst()).trimmingCharacters(in: .whitespaces) }
            guard let open = header.lastIndex(of: "("), header.hasSuffix(")") else { continue }
            flush()
            let id = String(header[..<open]).trimmingCharacters(in: .whitespaces)
            let version = String(header[header.index(after: open)..<header.index(before: header.endIndex)])
            guard !id.isEmpty, !id.contains(" ") else { continue }
            current = (id, version.isEmpty ? nil : version, [:])
        }
        flush()
        // The same extension can be registered from two copies of its app; keep one per id.
        var seen = Set<String>()
        return result.filter { seen.insert($0.extensionID).inserted }
    }

    /// "/Applications/1Blocker.app/Contents/PlugIns/X.appex" -> "1Blocker".
    static func containingApp(_ path: String) -> String? {
        let parts = path.split(separator: "/")
        guard let app = parts.first(where: { $0.hasSuffix(".app") }) else { return nil }
        return String(app.dropLast(4))
    }
}
