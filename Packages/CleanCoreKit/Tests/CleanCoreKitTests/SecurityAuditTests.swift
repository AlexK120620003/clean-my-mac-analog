import Foundation
import Testing
@testable import CleanCoreKit

@Suite("Protection status")
struct ProtectionParserTests {
    @Test func systemIntegrity() {
        #expect(ProtectionParsers.systemIntegrity("System Integrity Protection status: enabled.\n").state == .on)
        #expect(ProtectionParsers.systemIntegrity("System Integrity Protection status: disabled.").state == .off)
        let custom = "System Integrity Protection status: unknown (Custom Configuration).\n\nConfiguration:\n\tKext Signing: enabled\n"
        #expect(ProtectionParsers.systemIntegrity(custom).state == .off)
        #expect(ProtectionParsers.systemIntegrity("csrutil: command not found").state == .unknown)
    }

    @Test func gatekeeperAndFileVault() {
        #expect(ProtectionParsers.gatekeeper("assessments enabled").state == .on)
        #expect(ProtectionParsers.gatekeeper("\nassessments disabled\n").state == .off)
        #expect(ProtectionParsers.gatekeeper("").state == .unknown)
        #expect(ProtectionParsers.fileVault("FileVault is On.").state == .on)
        #expect(ProtectionParsers.fileVault("FileVault is Off.").state == .off)
        #expect(ProtectionParsers.fileVault("FileVault is Off.\nEncryption in progress: Percent completed = 12").state == .on)
        #expect(ProtectionParsers.fileVault("Error: unable to read").state == .unknown)
    }

    @Test func firewall() {
        #expect(ProtectionParsers.firewall(globalState: "Firewall is enabled. (State = 1)").state == .on)
        let blockAll = ProtectionParsers.firewall(globalState: "Firewall is enabled. (State = 2)", stealthMode: "Firewall stealth mode is on")
        #expect(blockAll.state == .on && blockAll.detail.contains("blocking all") && blockAll.detail.contains("Stealth"))
        #expect(ProtectionParsers.firewall(globalState: "Firewall is disabled. (State = 0)", stealthMode: "Firewall stealth mode is off").state == .off)
        // No answer is never reported as "on".
        #expect(ProtectionParsers.firewall(globalState: "").state == .unknown)
    }

    @Test func xprotectAndUpdates() {
        let now = Date(timeIntervalSince1970: 1_000_000_000)
        let check = ProtectionParsers.xprotect(version: "5377", updated: now.addingTimeInterval(-23 * 86_400 - 60), now: now)
        #expect(check.state == .on && check.detail == "Version 5377, updated 23 days ago.")
        #expect(ProtectionParsers.xprotect(version: nil, updated: nil).state == .unknown)
        #expect(ProtectionParsers.securityUpdates(nil).state == .unknown)
        // Missing keys are the macOS default: on.
        #expect(ProtectionParsers.securityUpdates([:]).state == .on)
        #expect(ProtectionParsers.securityUpdates(["ConfigDataInstall": NSNumber(value: 1), "CriticalUpdateInstall": NSNumber(value: 0)]).state == .off)
        let manual = ProtectionParsers.securityUpdates(["ConfigDataInstall": true, "CriticalUpdateInstall": true, "AutomaticallyInstallMacOSUpdates": false])
        #expect(manual.state == .on && manual.detail.contains("by hand"))
    }
}

@Suite("Persistence audit")
struct PersistenceAuditTests {
    @Test func parsesSystemExtensions() {
        let output = """
        2 extension(s)
        --- com.apple.system_extension.network_extension
        enabled\tactive\tteamID\tbundleID (version)\tname\t[state]
        *\t*\t9BNSXJN65R\tcom.docker.vmnetd (1.2/3)\tDocker Network\t[activated enabled]
        --- com.apple.system_extension.endpoint_security
        enabled\tactive\tteamID\tbundleID (version)\tname\t[state]
        \t\tUBF8T346G9\tcom.microsoft.wdav.epsext (101.1/101.1)\tDefender\t[terminated waiting to uninstall on reboot]
        """
        let entries = SystemExtensionsParser.parse(output)
        #expect(entries.map(\.name) == ["Docker Network", "Defender"])
        #expect(entries[0].detail == "com.docker.vmnetd · team 9BNSXJN65R · network extension · activated enabled")
        #expect(entries[1].detail.contains("endpoint security"))
        #expect(SystemExtensionsParser.parse("0 extension(s)\n").isEmpty)
    }

    @Test func parsesProfiles() {
        let output = """
        alex[1] attribute: profileIdentifier: com.apple.ManagedSettings.macOS.7BE2
        _computerlevel[1] attribute: profileIdentifier: com.example.wifi
        There are 2 configuration profiles installed
        """
        let entries = ProfilesParser.parse(output)
        #expect(entries.count == 2)
        #expect(!entries[0].needsAttention && entries[0].detail.hasSuffix("user alex"))
        #expect(entries[1].needsAttention && entries[1].name == "com.example.wifi" && entries[1].detail.hasSuffix("this Mac"))
        #expect(ProfilesParser.parse("There are no configuration profiles installed for 'alex'").isEmpty)
    }

    @Test func parsesCrontab() {
        let output = """
        # backup
        MAILTO=me@example.com
        0 3 * * * /usr/local/bin/backup.sh --all
        @reboot /Users/me/bin/agent

        """
        let entries = CrontabParser.parse(output)
        #expect(entries.map(\.name) == ["backup.sh", "agent"])
        #expect(entries.filter(\.needsAttention).count == 2)
        #expect(CrontabParser.parse("crontab: no crontab for alex").isEmpty)
    }

    @Test func startupItemsBecomeEntriesWithConcerns() {
        let home = "/Users/me"
        let signed = StartupItem(name: "Docker", label: "com.docker.vmnetd", kind: .daemon,
                                 plistURL: URL(fileURLWithPath: "/Library/LaunchDaemons/com.docker.vmnetd.plist"),
                                 executableURL: URL(fileURLWithPath: "/Library/PrivilegedHelperTools/com.docker.vmnetd"),
                                 executableState: .present, signature: SignatureInfo(signature: .notarized, developer: "Docker Inc"))
        let unsigned = StartupItem(name: "Updater", label: "com.example.updater", kind: .userAgent,
                                   plistURL: URL(fileURLWithPath: "/Users/me/Library/LaunchAgents/com.example.updater.plist"),
                                   executableURL: URL(fileURLWithPath: "/Users/me/bin/updater"),
                                   executableState: .present, signature: SignatureInfo(signature: .unsigned))
        let missing = StartupItem(name: "Old", label: "com.old.agent", kind: .userAgent,
                                  executableURL: URL(fileURLWithPath: "/Applications/Old.app/Contents/MacOS/Old"),
                                  executableState: .missing, signature: .unknown)
        let entries = PersistenceAudit.sorted([signed, unsigned, missing].map { PersistenceAudit.entry(for: $0, home: home) })
        #expect(entries.map(\.name) == ["Old", "Updater", "Docker"])
        #expect(entries[0].concern == "Its program is missing" && entries[0].fileURL == nil)
        #expect(entries[1].detail == "~/Library/LaunchAgents/com.example.updater.plist" && entries[1].fileURL != nil)
        #expect(entries[2].kind == .launchDaemon && !entries[2].needsAttention && entries[2].developer == "Docker Inc")
    }

    @Test func browserExtensionsAreListedOncePerBrowser() {
        func ext(_ id: String, _ name: String, profile: String, enabled: Bool? = true, allSites: Bool = false) -> BrowserExtension {
            BrowserExtension(browserID: "chrome", profile: profile, extensionID: id, name: name, version: "1", kind: .addOn,
                             isEnabled: enabled, hasAllSitesAccess: allSites, url: nil, sizeBytes: 0, containingApp: nil)
        }
        let entries = PersistenceAudit.entries(for: [
            ext("aaa", "Docs Offline", profile: "Default"), ext("aaa", "Docs Offline", profile: "Profile 1"),
            ext("bbb", "Blocker", profile: "Default", allSites: true), ext("ccc", "Off", profile: "Default", enabled: false),
        ], browserName: "Google Chrome")
        #expect(entries.map(\.name) == ["Docs Offline", "Blocker"])
        #expect(entries[0].detail == "Google Chrome · 2 profiles · aaa")
        // Access to every website is a note, not something that needs attention.
        #expect(entries[1].note == "All websites" && !entries[1].needsAttention)
    }
}
