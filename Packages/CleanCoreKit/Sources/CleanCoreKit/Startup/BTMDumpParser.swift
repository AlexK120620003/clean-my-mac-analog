import Foundation

/// One item from the Background Task Management database, as printed by `sfltool dumpbtm`.
public struct BTMRecord: Sendable, Hashable {
    /// UID of the "Records for UID n" section the item was listed under.
    public var uid: Int?
    public var uuid: String?
    public var name: String?
    public var developerName: String?
    public var teamIdentifier: String?
    /// Raw type text without the hex flags: "app", "login item", "legacy agent", "agent", "developer"...
    public var type: String
    /// Disposition flags: "enabled", "disabled", "allowed", "disallowed", "visible", "notified"...
    public var disposition: [String]
    public var identifier: String?
    public var url: URL?
    public var executablePath: String?
    public var bundleIdentifier: String?
    public var parentIdentifier: String?

    public init(
        uid: Int? = nil, uuid: String? = nil, name: String? = nil, developerName: String? = nil,
        teamIdentifier: String? = nil, type: String = "", disposition: [String] = [], identifier: String? = nil,
        url: URL? = nil, executablePath: String? = nil, bundleIdentifier: String? = nil, parentIdentifier: String? = nil
    ) {
        self.uid = uid
        self.uuid = uuid
        self.name = name
        self.developerName = developerName
        self.teamIdentifier = teamIdentifier
        self.type = type
        self.disposition = disposition
        self.identifier = identifier
        self.url = url
        self.executablePath = executablePath
        self.bundleIdentifier = bundleIdentifier
        self.parentIdentifier = parentIdentifier
    }

    public enum Category: Sendable, Equatable {
        /// App opened at login (SMAppService.mainApp or a legacy shared-file-list login item).
        case loginItem
        /// Plist in /Library/Launch* or ~/Library/LaunchAgents, tracked by BTM.
        case legacyAgent
        case legacyDaemon
        /// Agent or daemon registered through SMAppService from inside an app bundle.
        case appAgent
        case appDaemon
        /// Grouping record for a developer, extension types and anything new. Not shown.
        case other
    }

    public var category: Category {
        let t = type.lowercased()
        if t.contains("developer") || t.contains("curated") || t.contains("spotlight") || t.contains("quicklook") {
            return .other
        }
        if t.contains("legacy") && t.contains("daemon") { return .legacyDaemon }
        if t.contains("legacy") && t.contains("agent") { return .legacyAgent }
        if t.contains("daemon") { return .appDaemon }
        if t.contains("agent") { return .appAgent }
        if t.contains("login item") || t.hasPrefix("app") { return .loginItem }
        return .other
    }

    /// "Allow in the Background" switch. nil when the disposition says neither.
    public var isAllowed: Bool? {
        let flags = Set(disposition.map { $0.lowercased() })
        if flags.contains("disabled") || flags.contains("disallowed") { return false }
        if flags.contains("enabled") { return true }
        return nil
    }
}

/// Parser for `sfltool dumpbtm`. The format is undocumented and changes between macOS
/// releases (PLAN.md, risk 4), so the parser is lenient: it reads "Key: value" lines inside
/// " #n:" item blocks, skips anything it does not recognise and never throws.
///
/// ```
/// ========================
///  Records for UID 501 : 5D8E1B0A-...
/// ========================
///  Items:
///
///  #1:
///                  UUID: 8E6F...
///                  Name: Docker
///        Developer Name: Docker Inc
///       Team Identifier: 9BNSXJN65R
///                  Type: app (0x2)
///           Disposition: [enabled, allowed, visible, notified] (0xb)
///            Identifier: 2.com.docker.docker
///                   URL: file:///Applications/Docker.app/
///     Bundle Identifier: com.docker.docker
/// ```
public enum BTMDumpParser {
    public static func parse(_ output: String) -> [BTMRecord] {
        var records: [BTMRecord] = []
        var current: BTMRecord?
        var currentUID: Int?

        func flush() {
            if let record = current, record.uuid != nil || record.identifier != nil || record.name != nil {
                records.append(record)
            }
            current = nil
        }

        for rawLine in output.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }

            if line.hasPrefix("Records for UID") {
                flush()
                currentUID = parseUID(line)
                continue
            }
            if line.hasPrefix("====") {
                continue
            }
            if isItemHeader(line) {
                flush()
                current = BTMRecord(uid: currentUID)
                continue
            }
            guard current != nil else { continue }

            // "#1: 16.com.example" inside "Embedded Item Identifiers:" lists.
            if line.hasPrefix("#") {
                continue
            }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            // An empty value starts a nested list ("Embedded Item Identifiers:"); its entries are skipped above.
            if value.isEmpty { continue }
            apply(key: key, value: value, to: &current!)
        }
        flush()
        return records
    }

    static func isItemHeader(_ line: String) -> Bool {
        // "#12:" with nothing after the colon.
        guard line.hasPrefix("#"), line.hasSuffix(":") else { return false }
        let digits = line.dropFirst().dropLast()
        return !digits.isEmpty && digits.allSatisfy(\.isNumber)
    }

    static func parseUID(_ line: String) -> Int? {
        // "Records for UID 501 : 5D8E..." or "Records for UID -2 : ..."
        let rest = line.dropFirst("Records for UID".count).trimmingCharacters(in: .whitespaces)
        let token = rest.prefix { $0 == "-" || $0.isNumber }
        return Int(token)
    }

    static func apply(key: String, value: String, to record: inout BTMRecord) {
        let clean = value == "(null)" ? nil : value
        switch key.lowercased() {
        case "uuid": record.uuid = clean
        case "name": record.name = clean
        case "developer name": record.developerName = clean
        case "team identifier": record.teamIdentifier = clean
        case "type": record.type = stripFlags(value)
        case "disposition": record.disposition = parseDisposition(value)
        case "identifier": record.identifier = clean
        case "url": record.url = clean.flatMap(parseURL)
        case "executable path": record.executablePath = clean
        case "bundle identifier": record.bundleIdentifier = clean
        case "parent identifier": record.parentIdentifier = clean
        default: break
        }
    }

    /// "legacy agent (0x10008)" -> "legacy agent".
    static func stripFlags(_ value: String) -> String {
        if let paren = value.range(of: " (0x") {
            return String(value[..<paren.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        return value.trimmingCharacters(in: .whitespaces)
    }

    /// "[enabled, allowed, visible, notified] (0xb)" -> ["enabled", "allowed", "visible", "notified"].
    static func parseDisposition(_ value: String) -> [String] {
        guard let open = value.firstIndex(of: "["), let close = value.firstIndex(of: "]"), open < close else {
            return stripFlags(value).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        return value[value.index(after: open)..<close]
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static func parseURL(_ value: String) -> URL? {
        if value.hasPrefix("file://"), let url = URL(string: value) {
            return url.isFileURL ? URL(fileURLWithPath: url.path) : url
        }
        if value.hasPrefix("/") { return URL(fileURLWithPath: value) }
        return URL(string: value)
    }

    /// Records relevant to the current user: their own section plus system-wide ones (UID 0 or
    /// unlabeled), deduplicated by identifier or UUID.
    ///
    /// macOS writes paths inside the user's home folder with the user id in place of the name
    /// ("/Users/501/Library/LaunchAgents/x.plist"). With `home` given they become real paths;
    /// otherwise every such item looks missing and no plist finds its record.
    public static func relevant(_ records: [BTMRecord], uid: Int, home: URL? = nil) -> [BTMRecord] {
        var seen = Set<String>()
        var result: [BTMRecord] = []
        for record in records where record.uid == nil || record.uid == uid || record.uid == 0 {
            let key = record.identifier ?? record.uuid ?? record.url?.path ?? UUID().uuidString
            guard seen.insert(key).inserted else { continue }
            var record = record
            if let home {
                if let url = record.url, url.isFileURL, let path = homePath(url.path, uid: uid, home: home) {
                    record.url = URL(fileURLWithPath: path)
                }
                if let path = record.executablePath.flatMap({ homePath($0, uid: uid, home: home) }) { record.executablePath = path }
            }
            result.append(record)
        }
        return result
    }

    /// "/Users/501/Library/x" -> "<home>/Library/x" for the current user's id; nil for any other path.
    static func homePath(_ path: String, uid: Int, home: URL) -> String? {
        let prefix = "/Users/\(uid)"
        guard path == prefix || path.hasPrefix(prefix + "/") else { return nil }
        // A user whose short name really is the number keeps the path as it is.
        guard home.path != prefix else { return nil }
        return home.path + path.dropFirst(prefix.count)
    }
}
