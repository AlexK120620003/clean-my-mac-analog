import Foundation

// Security screen: the state of the protections macOS ships with, and everything that is set
// up to run or load by itself (startup items, system extensions, configuration profiles,
// browser extensions, cron jobs). Parsers and models here; CleanMacKit runs the system tools.

public enum ProtectionKind: String, Sendable, CaseIterable, Hashable {
    case systemIntegrity, gatekeeper, fileVault, firewall, xprotect, securityUpdates

    public var title: String {
        switch self {
        case .systemIntegrity: "System Integrity Protection"
        case .gatekeeper: "Gatekeeper"
        case .fileVault: "FileVault"
        case .firewall: "Firewall"
        case .xprotect: "XProtect"
        case .securityUpdates: "Automatic security updates"
        }
    }
}

public enum ProtectionState: String, Sendable, Hashable {
    case on
    /// Off or weakened: worth the user's attention.
    case off
    /// The tool gave no answer we understand. Never shown as "on".
    case unknown
}

public struct ProtectionCheck: Sendable, Hashable, Identifiable {
    public let kind: ProtectionKind
    public let state: ProtectionState
    public let detail: String

    public var id: ProtectionKind { kind }

    public init(_ kind: ProtectionKind, _ state: ProtectionState, _ detail: String) {
        self.kind = kind
        self.state = state
        self.detail = detail
    }
}

/// Turns the output of `csrutil`, `spctl`, `fdesetup`, `socketfilterfw` and the Software Update
/// preferences into checks. Anything unexpected becomes `.unknown` with the tool's own words.
public enum ProtectionParsers {
    private static func unknown(_ kind: ProtectionKind, _ output: String) -> ProtectionCheck {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstLine = text.split(separator: "\n").first.map(String.init) ?? ""
        return ProtectionCheck(kind, .unknown, firstLine.isEmpty ? "Could not be checked." : "Could not be checked: \(firstLine)")
    }

    /// `csrutil status`: "System Integrity Protection status: enabled."
    public static func systemIntegrity(_ output: String) -> ProtectionCheck {
        let text = output.lowercased()
        guard let range = text.range(of: "status:") else { return unknown(.systemIntegrity, output) }
        let status = text[range.upperBound...]
        if status.contains("custom configuration") {
            return ProtectionCheck(.systemIntegrity, .off, "Partly disabled (custom configuration). Turn it back on from Recovery with csrutil enable.")
        }
        if status.contains("enabled") { return ProtectionCheck(.systemIntegrity, .on, "Enabled. Protects system files from modification.") }
        if status.contains("disabled") {
            return ProtectionCheck(.systemIntegrity, .off, "Disabled. Turn it back on from Recovery with csrutil enable.")
        }
        return unknown(.systemIntegrity, output)
    }

    /// `spctl --status`: "assessments enabled" or "assessments disabled".
    public static func gatekeeper(_ output: String) -> ProtectionCheck {
        let text = output.lowercased()
        if text.contains("assessments enabled") {
            return ProtectionCheck(.gatekeeper, .on, "On. Apps from unidentified developers are checked before they open.")
        }
        if text.contains("assessments disabled") {
            return ProtectionCheck(.gatekeeper, .off, "Off. Any downloaded app opens without a check.")
        }
        return unknown(.gatekeeper, output)
    }

    /// `fdesetup status`: "FileVault is On.", "FileVault is Off.", plus progress lines while converting.
    public static func fileVault(_ output: String) -> ProtectionCheck {
        let text = output.lowercased()
        if text.contains("encryption in progress") { return ProtectionCheck(.fileVault, .on, "Turning on: the startup disk is being encrypted.") }
        if text.contains("decryption in progress") { return ProtectionCheck(.fileVault, .off, "Turning off: the startup disk is being decrypted.") }
        if text.contains("filevault is on") { return ProtectionCheck(.fileVault, .on, "On. The startup disk is encrypted.") }
        if text.contains("filevault is off") {
            return ProtectionCheck(.fileVault, .off, "Off. Anyone with the Mac in hand can read the disk.")
        }
        return unknown(.fileVault, output)
    }

    /// `socketfilterfw --getglobalstate` ("Firewall is enabled. (State = 1)") and `--getstealthmode`.
    public static func firewall(globalState: String, stealthMode: String = "") -> ProtectionCheck {
        let text = globalState.lowercased()
        let stealth = stealthMode.lowercased()
        let stealthNote = stealth.contains("stealth mode is on") || stealth.contains("stealth mode enabled") ? " Stealth mode is on." : ""
        if text.contains("state = 2") { return ProtectionCheck(.firewall, .on, "On, blocking all incoming connections.\(stealthNote)") }
        if text.contains("state = 1") || text.contains("firewall is enabled") {
            return ProtectionCheck(.firewall, .on, "On. Incoming connections are filtered per app.\(stealthNote)")
        }
        if text.contains("state = 0") || text.contains("firewall is disabled") {
            return ProtectionCheck(.firewall, .off, "Off. Turn it on if you use public networks.")
        }
        return unknown(.firewall, globalState)
    }

    /// XProtect definitions: version and when macOS last updated them.
    public static func xprotect(version: String?, updated: Date?, now: Date = Date()) -> ProtectionCheck {
        guard let version, !version.isEmpty else { return ProtectionCheck(.xprotect, .unknown, "The XProtect definitions were not found.") }
        guard let updated else { return ProtectionCheck(.xprotect, .on, "Version \(version).") }
        let days = max(0, Int(now.timeIntervalSince(updated) / 86_400))
        let ago = days == 0 ? "today" : days == 1 ? "yesterday" : "\(days) days ago"
        return ProtectionCheck(.xprotect, .on, "Version \(version), updated \(ago).")
    }

    /// `/Library/Preferences/com.apple.SoftwareUpdate.plist`. A missing key means the macOS default (on).
    public static func securityUpdates(_ preferences: [String: Any]?) -> ProtectionCheck {
        guard let preferences else { return ProtectionCheck(.securityUpdates, .unknown, "The Software Update settings could not be read.") }
        func flag(_ key: String) -> Bool { (preferences[key] as? NSNumber)?.boolValue ?? (preferences[key] as? Bool) ?? true }
        let responses = flag("ConfigDataInstall") && flag("CriticalUpdateInstall")
        guard responses else {
            return ProtectionCheck(.securityUpdates, .off, "Off. Turn on “Install Security Responses and system files” in Software Update.")
        }
        let system = (preferences["AutomaticallyInstallMacOSUpdates"] as? NSNumber)?.boolValue ?? false
        return ProtectionCheck(.securityUpdates, .on, "Security responses and system files install automatically."
            + (system ? "" : " macOS updates are installed by hand."))
    }
}

/// Where a persistence entry comes from.
public enum PersistenceKind: String, Sendable, Hashable, CaseIterable {
    case loginItem, launchAgent, launchDaemon, appService, systemExtension, profile, browserExtension, cronJob

    public var title: String {
        switch self {
        case .loginItem: "Login item"
        case .launchAgent: "Launch agent"
        case .launchDaemon: "Launch daemon"
        case .appService: "App background service"
        case .systemExtension: "System extension"
        case .profile: "Configuration profile"
        case .browserExtension: "Browser extension"
        case .cronJob: "Cron job"
        }
    }
}

/// One thing that runs or loads by itself.
public struct PersistenceEntry: Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let kind: PersistenceKind
    /// Path, identifier or command shown under the name.
    public let detail: String
    /// nil when a signature does not apply (profiles, cron lines, browser extensions).
    public let signature: CodeSignature?
    public let developer: String?
    /// Program file, for "Reveal" and the hash lookup.
    public let fileURL: URL?
    /// Why this entry is worth a look, if it is.
    public let concern: String?
    /// Short neutral tag worth knowing but not a problem by itself ("All websites").
    public let note: String?
    /// Id of the matching row on the Startup Items screen.
    public let startupItemID: String?

    public init(id: String, name: String, kind: PersistenceKind, detail: String, signature: CodeSignature? = nil, developer: String? = nil,
                fileURL: URL? = nil, concern: String? = nil, note: String? = nil, startupItemID: String? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.detail = detail
        self.signature = signature
        self.developer = developer
        self.fileURL = fileURL
        self.concern = concern
        self.note = note
        self.startupItemID = startupItemID
    }

    public var needsAttention: Bool { concern != nil }
}

public enum PersistenceAudit {
    public static func entry(for item: StartupItem, home: String) -> PersistenceEntry {
        let kind: PersistenceKind = switch item.kind {
        case .loginItem: .loginItem
        case .userAgent, .globalAgent: .launchAgent
        case .daemon: .launchDaemon
        case .appService: .appService
        }
        let path = item.plistURL?.path ?? item.executableURL?.path ?? item.label
        var concern: String?
        if item.problem != nil {
            concern = "Its launchd file cannot be read"
        } else if item.executableState == .missing {
            concern = "Its program is missing"
        } else if item.signature.signature.isSuspicious {
            concern = switch item.signature.signature {
            case .invalid: "The signature is broken: the program changed after it was signed"
            case .adHoc: "Signed without a developer identity"
            default: "Not signed: macOS cannot tell who made it"
            }
        }
        return PersistenceEntry(id: "startup:" + item.id, name: item.name, kind: kind, detail: PathFormat.abbreviated(path, home: home),
                                signature: item.signature.signature, developer: item.developer ?? item.signature.developer,
                                fileURL: item.executableState == .present ? item.executableURL : nil, concern: concern, startupItemID: item.id)
    }

    /// One entry per extension of a browser, however many profiles have it. Extensions that are
    /// switched off do not load and are left out. Access to every website is common (ad blockers,
    /// password managers), so it is a note, not a concern.
    public static func entries(for extensions: [BrowserExtension], browserName: String) -> [PersistenceEntry] {
        var order: [String] = []
        var groups: [String: [BrowserExtension]] = [:]
        for ext in extensions where ext.isEnabled != false {
            if groups[ext.extensionID] == nil { order.append(ext.extensionID) }
            groups[ext.extensionID, default: []].append(ext)
        }
        return order.compactMap { id in
            guard let group = groups[id], let first = group.first else { return nil }
            let profiles = Set(group.map(\.profile)).count
            let detail = [browserName, profiles > 1 ? "\(profiles) profiles" : nil, first.containingApp ?? first.extensionID]
                .compactMap { $0 }.joined(separator: " · ")
            return PersistenceEntry(id: "browser:\(first.browserID)/\(id)", name: first.name, kind: .browserExtension, detail: detail,
                                    note: group.contains(where: \.hasAllSitesAccess) ? "All websites" : nil)
        }
    }

    /// Entries worth a look first, then by kind, then by name.
    public static func sorted(_ entries: [PersistenceEntry]) -> [PersistenceEntry] {
        let order = Dictionary(uniqueKeysWithValues: PersistenceKind.allCases.enumerated().map { ($1, $0) })
        return entries.sorted { a, b in
            if a.needsAttention != b.needsAttention { return a.needsAttention }
            if a.kind != b.kind { return (order[a.kind] ?? 0) < (order[b.kind] ?? 0) }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }
}

/// `systemextensionsctl list`: a "--- category" line, a header, then tab-separated rows
/// "enabled active teamID bundleID (version) name [state]".
public enum SystemExtensionsParser {
    public static func parse(_ output: String) -> [PersistenceEntry] {
        var result: [PersistenceEntry] = []
        var category = ""
        for line in output.split(separator: "\n", omittingEmptySubsequences: true).map(String.init) {
            if line.hasPrefix("---") {
                category = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
                continue
            }
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard fields.count >= 5, fields[2] != "teamID" else { continue }
            let bundle = fields[3].split(separator: " ").first.map(String.init) ?? fields[3]
            let state = fields.count > 5 ? fields[5].trimmingCharacters(in: CharacterSet(charactersIn: "[]")) : ""
            let active = fields[0] == "*" && fields[1] == "*"
            let kindName = category.split(separator: ".").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? "system extension"
            let detail = [bundle, "team \(fields[2])", kindName, state.isEmpty ? (active ? "active" : "not active") : state].joined(separator: " · ")
            result.append(PersistenceEntry(id: "sysext:\(bundle)", name: fields[4].isEmpty ? bundle : fields[4], kind: .systemExtension, detail: detail))
        }
        return result
    }
}

/// `profiles list`: "alex[1] attribute: profileIdentifier: com.example.wifi".
public enum ProfilesParser {
    public static func parse(_ output: String) -> [PersistenceEntry] {
        var seen = Set<String>()
        var result: [PersistenceEntry] = []
        for line in output.split(separator: "\n").map(String.init) {
            guard let range = line.range(of: "profileIdentifier:") else { continue }
            let identifier = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
            guard !identifier.isEmpty, seen.insert(identifier).inserted else { continue }
            let owner = line.split(separator: "[").first.map(String.init) ?? ""
            let scope = owner == "_computerlevel" ? "this Mac" : "user \(owner)"
            // Screen Time keeps its settings as a profile; it is Apple's own.
            let apple = identifier.hasPrefix("com.apple.")
            result.append(PersistenceEntry(id: "profile:\(identifier)", name: apple ? "Apple managed settings" : identifier, kind: .profile,
                                           detail: "\(identifier) · \(scope)",
                                           concern: apple ? nil : "A profile can change network, certificate and security settings"))
        }
        return result
    }
}

/// `crontab -l`: every line that is not blank, a comment or a variable assignment is a job.
public enum CrontabParser {
    public static func parse(_ output: String) -> [PersistenceEntry] {
        var result: [PersistenceEntry] = []
        for (index, raw) in output.split(separator: "\n").enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"), !line.lowercased().hasPrefix("crontab:") else { continue }
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            let isJob = line.hasPrefix("@") ? fields.count >= 2 : fields.count >= 6
            guard isJob else { continue }
            let command = fields.dropFirst(line.hasPrefix("@") ? 1 : 5).joined(separator: " ")
            let name = command.split(separator: " ").first.map { URL(fileURLWithPath: String($0)).lastPathComponent } ?? "cron job"
            result.append(PersistenceEntry(id: "cron:\(index)", name: name, kind: .cronJob, detail: line,
                                           concern: "Runs a command on a schedule outside launchd"))
        }
        return result
    }
}

/// Reads protection status and the persistence that Startup Items does not cover. Calls block.
public protocol SecurityService: Sendable {
    func protection() -> [ProtectionCheck]
    /// System extensions, configuration profiles and cron jobs.
    func otherPersistence() -> [PersistenceEntry]
    /// SHA-256 of a file as lowercase hex, nil when it cannot be read.
    func sha256(of file: URL) -> String?
}

/// Demo data mode: the sample values from the design brief.
public struct DemoSecurityService: SecurityService {
    public init() {}

    public func protection() -> [ProtectionCheck] {
        [
            ProtectionCheck(.systemIntegrity, .on, "Enabled. Protects system files from modification."),
            ProtectionCheck(.gatekeeper, .on, "On. Apps from unidentified developers are checked before they open."),
            ProtectionCheck(.fileVault, .on, "On. The startup disk is encrypted."),
            ProtectionCheck(.firewall, .off, "Off. Turn it on if you use public networks."),
            ProtectionCheck(.xprotect, .on, "Version 5312, updated 2 days ago."),
            ProtectionCheck(.securityUpdates, .on, "Security responses and system files install automatically."),
        ]
    }

    public func otherPersistence() -> [PersistenceEntry] {
        [
            PersistenceEntry(id: "sysext:com.parallels.desktop.networkextension", name: "Parallels networking", kind: .systemExtension,
                             detail: "com.parallels.desktop.networkextension · team 4C6364ACXT · network extension · activated enabled"),
            PersistenceEntry(id: "profile:com.example.wifi.profile", name: "com.example.wifi.profile", kind: .profile,
                             detail: "com.example.wifi.profile · this Mac", concern: "A profile can change network, certificate and security settings"),
        ]
    }

    public func sha256(of file: URL) -> String? { nil }
}
