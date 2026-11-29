import Foundation

// WP8: app permissions (TCC). We only read TCC.db (writing it is blocked by SIP) and reset
// single decisions with `tccutil reset <service> <bundle id>`, as PLAN.md 2.8 describes.

/// A permission type as System Settings shows it.
public struct TCCServiceInfo: Sendable, Hashable, Identifiable {
    /// Database key, e.g. "kTCCServiceCamera".
    public let id: String
    public let title: String
    public let symbol: String
    /// Anchor of the System Settings pane, e.g. "Privacy_Camera". Empty opens Privacy & Security.
    public let settingsAnchor: String
    public let order: Int

    public init(id: String, title: String, symbol: String, settingsAnchor: String, order: Int) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.settingsAnchor = settingsAnchor
        self.order = order
    }

    /// The service name `tccutil` takes ("Camera" for "kTCCServiceCamera").
    public var resetName: String {
        id.hasPrefix(Self.prefix) ? String(id.dropFirst(Self.prefix.count)) : id
    }

    public var settingsURL: String {
        let base = "x-apple.systempreferences:com.apple.preference.security"
        return settingsAnchor.isEmpty ? base : base + "?" + settingsAnchor
    }

    static let prefix = "kTCCService"

    /// Services the screen knows by name, in display order (design brief 5.14 first).
    public static let known: [TCCServiceInfo] = {
        let list: [(String, String, String, String)] = [
            ("Camera", "Camera", "camera", "Privacy_Camera"),
            ("Microphone", "Microphone", "mic", "Privacy_Microphone"),
            ("ScreenCapture", "Screen Recording", "rectangle.dashed.badge.record", "Privacy_ScreenCapture"),
            ("SystemPolicyAllFiles", "Full Disk Access", "externaldrive.badge.checkmark", "Privacy_AllFiles"),
            ("Accessibility", "Accessibility", "accessibility", "Privacy_Accessibility"),
            ("ListenEvent", "Input Monitoring", "keyboard", "Privacy_ListenEvent"),
            ("PostEvent", "Accessibility (synthetic input)", "cursorarrow.click", "Privacy_Accessibility"),
            ("AppleEvents", "Automation", "gearshape.2", "Privacy_Automation"),
            ("SystemPolicyAppBundles", "App Management", "app.badge", "Privacy_AppBundles"),
            ("DeveloperTool", "Developer Tools", "hammer", "Privacy_DevTools"),
            ("AddressBook", "Contacts", "person.crop.circle", "Privacy_Contacts"),
            ("Calendar", "Calendars", "calendar", "Privacy_Calendars"),
            ("Reminders", "Reminders", "list.bullet", "Privacy_Reminders"),
            ("Photos", "Photos", "photo", "Privacy_Photos"),
            ("SystemPolicyDesktopFolder", "Desktop folder", "menubar.dock.rectangle", "Privacy_FilesAndFolders"),
            ("SystemPolicyDocumentsFolder", "Documents folder", "doc", "Privacy_FilesAndFolders"),
            ("SystemPolicyDownloadsFolder", "Downloads folder", "arrow.down.circle", "Privacy_FilesAndFolders"),
            ("SystemPolicyNetworkVolumes", "Network volumes", "network", "Privacy_FilesAndFolders"),
            ("SystemPolicyRemovableVolumes", "Removable volumes", "externaldrive", "Privacy_FilesAndFolders"),
            ("FileProviderDomain", "Files in cloud storage", "icloud", "Privacy_FilesAndFolders"),
            ("BluetoothAlways", "Bluetooth", "dot.radiowaves.left.and.right", "Privacy_Bluetooth"),
            ("SpeechRecognition", "Speech Recognition", "waveform", "Privacy_SpeechRecognition"),
            ("MediaLibrary", "Media & Apple Music", "music.note", "Privacy_Media"),
        ]
        return list.enumerated().map { index, entry in
            TCCServiceInfo(id: TCCServiceInfo.prefix + entry.0, title: entry.1, symbol: entry.2, settingsAnchor: entry.3, order: index)
        }
    }()

    /// Known info, or a readable fallback for services added in later macOS versions.
    public static func info(for key: String) -> TCCServiceInfo {
        if let known = known.first(where: { $0.id == key }) { return known }
        let bare = key.hasPrefix(prefix) ? String(key.dropFirst(prefix.count)) : key
        return TCCServiceInfo(id: key, title: bare, symbol: "lock.shield", settingsAnchor: "", order: 1_000)
    }
}

/// Which TCC database a decision lives in. System-wide services (Screen Recording, Full Disk
/// Access, Accessibility) are in /Library and need administrator rights to reset.
public enum TCCDatabaseScope: String, Sendable, Hashable, Codable {
    case user
    case system
}

public enum TCCAuthorization: String, Sendable, Hashable {
    case allowed
    case denied
    case limited
    case unknown

    /// `access.auth_value`: 0 denied, 1 unknown, 2 allowed, 3 limited.
    public init(authValue: Int) {
        switch authValue {
        case 0: self = .denied
        case 2: self = .allowed
        case 3: self = .limited
        default: self = .unknown
        }
    }
}

/// One row of the `access` table, as read from TCC.db.
public struct TCCRow: Sendable, Hashable {
    public let service: String
    public let client: String
    /// 0: bundle identifier, 1: absolute path of an executable.
    public let clientType: Int
    public let authValue: Int
    /// Seconds since 1970.
    public let lastModified: Int64?
    /// Automation target (bundle id), for kTCCServiceAppleEvents.
    public let indirectObject: String?

    public init(service: String, client: String, clientType: Int, authValue: Int, lastModified: Int64?, indirectObject: String?) {
        self.service = service
        self.client = client
        self.clientType = clientType
        self.authValue = authValue
        self.lastModified = lastModified
        self.indirectObject = indirectObject
    }
}

public enum TCCReadError: Error, Equatable, LocalizedError {
    /// The database exists but macOS refused to open it (Full Disk Access is off).
    case noAccess
    case unreadable(String)

    public var errorDescription: String? {
        switch self {
        case .noAccess: "Full Disk Access is needed to read app permissions."
        case let .unreadable(message): message
        }
    }
}

/// Reads the `access` table of a TCC database, read-only. Implemented with SQLite in CleanMacKit.
public protocol TCCDatabaseReading: Sendable {
    func rows(in database: URL) throws -> [TCCRow]
}

public struct TCCEntry: Sendable, Hashable, Identifiable {
    public let service: TCCServiceInfo
    /// Bundle identifier or executable path.
    public let client: String
    public let clientIsPath: Bool
    public let authorization: TCCAuthorization
    public let scope: TCCDatabaseScope
    public let lastModified: Date?
    public let indirectObject: String?

    public init(service: TCCServiceInfo, client: String, clientIsPath: Bool, authorization: TCCAuthorization,
                scope: TCCDatabaseScope, lastModified: Date?, indirectObject: String?) {
        self.service = service
        self.client = client
        self.clientIsPath = clientIsPath
        self.authorization = authorization
        self.scope = scope
        self.lastModified = lastModified
        self.indirectObject = indirectObject
    }

    public init(row: TCCRow, scope: TCCDatabaseScope) {
        self.init(service: .info(for: row.service), client: row.client, clientIsPath: row.clientType == 1,
                  authorization: TCCAuthorization(authValue: row.authValue), scope: scope,
                  lastModified: row.lastModified.flatMap { $0 > 0 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil },
                  indirectObject: row.indirectObject)
    }

    public var id: String { "\(scope.rawValue):\(service.id):\(client):\(indirectObject ?? "")" }

    /// `tccutil` resets by bundle identifier only; command line tools (path clients) are
    /// managed in System Settings.
    public var canReset: Bool {
        !clientIsPath && TCCPermissions.isValidBundleID(client) && TCCPermissions.isValidServiceName(service.resetName)
    }
}

public struct TCCGroup: Sendable, Identifiable {
    public let service: TCCServiceInfo
    public let entries: [TCCEntry]
    public var id: String { service.id }
}

public struct TCCSnapshot: Sendable {
    public let entries: [TCCEntry]
    /// nil when the database was read; otherwise why not.
    public let userError: TCCReadError?
    public let systemError: TCCReadError?

    public init(entries: [TCCEntry], userError: TCCReadError?, systemError: TCCReadError?) {
        self.entries = entries
        self.userError = userError
        self.systemError = systemError
    }

    public var needsFullDiskAccess: Bool { userError == .noAccess || systemError == .noAccess }

    /// One group per service, known services in catalog order, entries by client name.
    public var groups: [TCCGroup] {
        Dictionary(grouping: entries, by: \.service)
            .map { TCCGroup(service: $0.key, entries: $0.value.sorted { $0.client.localizedCaseInsensitiveCompare($1.client) == .orderedAscending }) }
            .sorted { ($0.service.order, $0.service.title) < ($1.service.order, $1.service.title) }
    }
}

public struct TCCResetOutcome: Sendable {
    /// Human-readable commands, for the toast and the log.
    public let commands: [String]
    public let dryRun: Bool
}

public enum TCCResetError: Error, Equatable, LocalizedError {
    case notResettable(String)
    case failed(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case let .notResettable(client): "\(client) is managed in System Settings."
        case let .failed(message): message
        case .cancelled: "Cancelled at the password prompt."
        }
    }
}

/// Reads both TCC databases and resets single decisions.
public struct TCCPermissions: Sendable {
    public static let tccutilPath = "/usr/bin/tccutil"
    public static let systemDatabase = URL(fileURLWithPath: "/Library/Application Support/com.apple.TCC/TCC.db")

    public let reader: TCCDatabaseReading
    public let processRunner: ProcessRunning
    public let privileged: PrivilegedRunner
    public let log: OperationLogging?
    public let home: URL
    public let clock: @Sendable () -> Date

    public init(reader: TCCDatabaseReading, processRunner: ProcessRunning, privileged: PrivilegedRunner,
                log: OperationLogging?, home: URL, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.reader = reader
        self.processRunner = processRunner
        self.privileged = privileged
        self.log = log
        self.home = home
        self.clock = clock
    }

    public var userDatabase: URL {
        home.appendingPathComponent("Library/Application Support/com.apple.TCC/TCC.db")
    }

    public func snapshot() -> TCCSnapshot {
        var entries: [TCCEntry] = []
        var errors: [TCCDatabaseScope: TCCReadError] = [:]
        for (scope, url) in [(TCCDatabaseScope.user, userDatabase), (.system, Self.systemDatabase)] {
            do {
                entries += try reader.rows(in: url).map { TCCEntry(row: $0, scope: scope) }
            } catch let error as TCCReadError {
                errors[scope] = error
            } catch {
                errors[scope] = .unreadable(String(describing: error))
            }
        }
        return TCCSnapshot(entries: entries, userError: errors[.user], systemError: errors[.system])
    }

    /// Resets one decision so the app asks again. User decisions reset without a password;
    /// system-wide ones go through `PrivilegedRunner`.
    public func reset(_ entry: TCCEntry, dryRun: Bool) async throws -> TCCResetOutcome {
        guard entry.canReset else { throw TCCResetError.notResettable(entry.client) }
        let display = "tccutil reset \(entry.service.resetName) \(entry.client)"
        let logLine = "tcc: \(entry.service.resetName) \(entry.client)"
        if dryRun {
            PrivacyLog.append(to: log, date: clock(), dryRun: true, succeeded: [logLine], failed: [])
            return TCCResetOutcome(commands: [display], dryRun: true)
        }
        do {
            switch entry.scope {
            case .user:
                let result = try await processRunner.run(Self.tccutilPath, ["reset", entry.service.resetName, entry.client])
                guard result.status == 0 else {
                    throw TCCResetError.failed(result.output.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            case .system:
                let command = try PrivilegedCommand.resetPermission(service: entry.service.resetName, bundleID: entry.client)
                _ = try await privileged.run([command], prompt: "CleanAnalog wants to reset the \(entry.service.title) permission of \(entry.client).")
            }
        } catch PrivilegedRunnerError.cancelled {
            throw TCCResetError.cancelled
        } catch let error as TCCResetError {
            PrivacyLog.append(to: log, date: clock(), dryRun: false, succeeded: [], failed: [(logLine, error.localizedDescription)])
            throw error
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            PrivacyLog.append(to: log, date: clock(), dryRun: false, succeeded: [], failed: [(logLine, message)])
            throw TCCResetError.failed(message)
        }
        PrivacyLog.append(to: log, date: clock(), dryRun: false, succeeded: [logLine], failed: [])
        return TCCResetOutcome(commands: [display], dryRun: false)
    }

    // MARK: Validation (shared with the privileged command factory)

    /// "Camera", "SystemPolicyAllFiles": letters only.
    public static func isValidServiceName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 64 && name.allSatisfy { $0.isASCII && $0.isLetter }
    }

    /// Reverse-DNS style identifier: ASCII letters, digits, ".", "-", "_"; no leading dot or dash.
    public static func isValidBundleID(_ id: String) -> Bool {
        guard let first = id.first, id.count <= 255, first.isASCII, first.isLetter || first.isNumber else { return false }
        return id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_") }
    }
}
