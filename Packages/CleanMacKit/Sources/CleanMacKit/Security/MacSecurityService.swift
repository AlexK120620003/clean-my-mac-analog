import CleanCoreKit
import CryptoKit
import Foundation

/// `SecurityService` on the system tools. Everything here only reads; none of it needs admin.
public struct MacSecurityService: SecurityService {
    public init() {}

    public func protection() -> [ProtectionCheck] {
        func run(_ tool: String, _ arguments: [String]) -> String {
            let result = ToolRunner.run(tool, arguments, timeout: 10)
            // `spctl --status` answers on stderr.
            return result.stdout + "\n" + result.stderr
        }
        let firewall = "/usr/libexec/ApplicationFirewall/socketfilterfw"
        let definitions = Self.xprotectDefinitions()
        return [
            ProtectionParsers.systemIntegrity(run("/usr/bin/csrutil", ["status"])),
            ProtectionParsers.gatekeeper(run("/usr/sbin/spctl", ["--status"])),
            ProtectionParsers.fileVault(run("/usr/bin/fdesetup", ["status"])),
            ProtectionParsers.firewall(globalState: run(firewall, ["--getglobalstate"]), stealthMode: run(firewall, ["--getstealthmode"])),
            ProtectionParsers.xprotect(version: definitions?.version, updated: definitions?.updated),
            ProtectionParsers.securityUpdates(NSDictionary(contentsOfFile: "/Library/Preferences/com.apple.SoftwareUpdate.plist") as? [String: Any]),
        ]
    }

    /// The newest of the two places macOS keeps the definitions (the second since macOS 15).
    private static func xprotectDefinitions() -> (version: String, updated: Date?)? {
        let bundles = ["/Library/Apple/System/Library/CoreServices/XProtect.bundle", "/var/protected/xprotect/XProtect.bundle"]
        var best: (version: String, updated: Date?)?
        for path in bundles {
            guard let info = NSDictionary(contentsOfFile: path + "/Contents/Info.plist"),
                  let version = info["CFBundleShortVersionString"] as? String else { continue }
            let updated = (try? FileManager.default.attributesOfItem(atPath: path + "/Contents/Resources/XProtect.yara"))?[.modificationDate] as? Date
                ?? (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
            if let current = best {
                let order = version.compare(current.version, options: .numeric)
                let newer = order == .orderedDescending || (order == .orderedSame && (updated ?? .distantPast) > (current.updated ?? .distantPast))
                if newer { best = (version, updated) }
            } else {
                best = (version, updated)
            }
        }
        return best
    }

    public func otherPersistence() -> [PersistenceEntry] {
        var result: [PersistenceEntry] = []
        let extensions = ToolRunner.run("/usr/bin/systemextensionsctl", ["list"], timeout: 15)
        if extensions.succeeded { result += SystemExtensionsParser.parse(extensions.stdout) }
        let profiles = ToolRunner.run("/usr/bin/profiles", ["list"], timeout: 15)
        result += ProfilesParser.parse(profiles.stdout + "\n" + profiles.stderr)
        let cron = ToolRunner.run("/usr/bin/crontab", ["-l"], timeout: 10)
        if cron.succeeded { result += CrontabParser.parse(cron.stdout) }
        return result
    }

    public func sha256(of file: URL) -> String? {
        // For an app or another bundle, the program inside it is what runs.
        var isDirectory: ObjCBool = false
        var file = file
        if FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory), isDirectory.boolValue {
            guard let executable = Bundle(url: file)?.executableURL else { return nil }
            file = executable
        }
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
