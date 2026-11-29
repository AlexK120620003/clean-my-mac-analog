import Foundation

/// A command the app may run as root (PLAN.md, section 5: "only a fixed list of commands").
///
/// The set is closed on purpose: every command has a fixed absolute executable from
/// `Executable`, and arguments come only from the factories below, which validate their input.
/// Nothing typed or picked in the UI (paths, free text) reaches the shell unchecked.
///
/// Other work packages that need root (WP1 system caches, WP3 apps in /Library, WP4 launch
/// daemons) add their own factories in a separate `extension PrivilegedCommand` file inside
/// CleanCoreKit and, if needed, one `Executable` case. Each addition is a contract change.
public struct PrivilegedCommand: Sendable, Hashable, CustomStringConvertible {
    /// Executables allowed to run as root. Absolute paths, so `PATH` never matters.
    public enum Executable: String, Sendable, CaseIterable {
        case dscacheutil = "/usr/bin/dscacheutil"
        case killall = "/usr/bin/killall"
        case mdutil = "/usr/bin/mdutil"
        case tmutil = "/usr/bin/tmutil"
        case purge = "/usr/sbin/purge"
        case diskutil = "/usr/sbin/diskutil"
        case periodic = "/usr/sbin/periodic"
        // WP8 (Privacy): forget Wi-Fi networks, reset TCC decisions stored in the system database.
        case networksetup = "/usr/sbin/networksetup"
        case tccutil = "/usr/bin/tccutil"

        public var name: String { rawValue.split(separator: "/").last.map(String.init) ?? rawValue }
    }

    public let executable: Executable
    public let arguments: [String]

    /// Internal on purpose: commands are built through the validated factories only.
    init(_ executable: Executable, _ arguments: [String] = []) {
        self.executable = executable
        self.arguments = arguments
    }

    /// Short form for the UI log, e.g. "tmutil deletelocalsnapshots /".
    public var description: String {
        ([executable.name] + arguments).joined(separator: " ")
    }

    /// Fully quoted shell form with the absolute executable path.
    public var shellLine: String {
        ([executable.rawValue] + arguments).map(ShellQuoting.quote).joined(separator: " ")
    }
}

public enum PrivilegedCommandError: Error, Equatable, LocalizedError {
    case invalidArgument(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidArgument(text): "Invalid argument: \(text)"
        }
    }
}

// MARK: - Maintenance commands (WP6)

extension PrivilegedCommand {
    /// Clears the Directory Services cache (part of "Flush DNS").
    public static let flushDirectoryCache = PrivilegedCommand(.dscacheutil, ["-flushcache"])
    /// Makes mDNSResponder drop its DNS cache (part of "Flush DNS").
    public static let restartMDNSResponder = PrivilegedCommand(.killall, ["-HUP", "mDNSResponder"])
    /// Erases and rebuilds the Spotlight index of the startup volume.
    public static let reindexSpotlight = PrivilegedCommand(.mdutil, ["-E", "/"])
    /// Deletes every local Time Machine snapshot on the startup volume (macOS 12+).
    public static let deleteAllLocalSnapshots = PrivilegedCommand(.tmutil, ["deletelocalsnapshots", "/"])
    /// Flushes the file cache. Rarely useful on modern macOS.
    public static let purgeMemory = PrivilegedCommand(.purge)
    /// Runs the BSD periodic maintenance scripts.
    public static let periodicAll = PrivilegedCommand(.periodic, ["daily", "weekly", "monthly"])

    /// Asks macOS to free `bytes` on the startup volume by thinning local snapshots.
    /// `urgency` is tmutil's 1 (low) ... 4 (highest).
    public static func thinLocalSnapshots(bytes: Int64, urgency: Int) throws -> PrivilegedCommand {
        guard bytes > 0 else { throw PrivilegedCommandError.invalidArgument("bytes must be positive") }
        guard (1...4).contains(urgency) else { throw PrivilegedCommandError.invalidArgument("urgency must be 1...4") }
        return PrivilegedCommand(.tmutil, ["thinlocalsnapshots", "/", String(bytes), String(urgency)])
    }

    /// Deletes one local Time Machine snapshot by its date ("2026-11-28-101530").
    public static func deleteLocalSnapshot(date: String) throws -> PrivilegedCommand {
        guard LocalSnapshot.isValidDate(date) else {
            throw PrivilegedCommandError.invalidArgument("not a snapshot date: \(date)")
        }
        return PrivilegedCommand(.tmutil, ["deletelocalsnapshots", date])
    }

    /// Resets ownership and permissions of a user's home folder. Never for root or system users.
    public static func resetUserPermissions(uid: UInt32) throws -> PrivilegedCommand {
        guard uid >= 500 else { throw PrivilegedCommandError.invalidArgument("uid \(uid) is not a regular user") }
        return PrivilegedCommand(.diskutil, ["resetUserPermissions", "/", String(uid)])
    }
}

// MARK: - Quoting

public enum ShellQuoting {
    private static let safe = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-./=:,+@%")

    /// POSIX sh quoting. Safe words stay as they are, everything else goes in single quotes.
    public static func quote(_ word: String) -> String {
        if !word.isEmpty, word.allSatisfy({ safe.contains($0) }) { return word }
        return "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

public enum AppleScriptQuoting {
    /// AppleScript string literal: backslashes and double quotes escaped.
    public static func string(_ text: String) -> String {
        let escaped = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"" + escaped + "\""
    }
}
