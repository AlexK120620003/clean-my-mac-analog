import Foundation
import Testing
@testable import CleanCoreKit

// MARK: - Fixtures

private struct StubSignatures: CodeSignatureChecking {
    let byPath: [String: SignatureInfo]
    func check(_ url: URL) -> SignatureInfo {
        byPath[url.path] ?? SignatureInfo(signature: .unsigned)
    }
}

private struct MissingFile: Error {}

private enum StartupFixture {
    static let home = "/Users/t"
    static let userAgents = "/Users/t/Library/LaunchAgents/"
    static let globalAgents = "/Library/LaunchAgents/"
    static let daemons = "/Library/LaunchDaemons/"

    static let locations: [StartupScanner.Location] = [
        StartupScanner.Location(directory: URL(fileURLWithPath: "/Users/t/Library/LaunchAgents", isDirectory: true), kind: .userAgent),
        StartupScanner.Location(directory: URL(fileURLWithPath: "/Library/LaunchAgents", isDirectory: true), kind: .globalAgent),
        StartupScanner.Location(directory: URL(fileURLWithPath: "/Library/LaunchDaemons", isDirectory: true), kind: .daemon),
    ]

    /// XML plist with `body` inside the top-level dict.
    static func plist(_ body: String) -> Data {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        \(body)
        </dict>
        </plist>
        """
        return Data(xml.utf8)
    }

    static func makeScanner(
        plists: [String: Data],
        directories: [String] = [],
        executables: [String] = [],
        signatures: [String: SignatureInfo] = [:]
    ) -> StartupScanner {
        let fs = InMemoryFileSystem(home: home)
        for location in locations { fs.addDirectory(location.directory.path) }
        for path in directories { fs.addDirectory(path) }
        for path in plists.keys { fs.addFile(path, size: 1) }
        for path in executables { fs.addFile(path, size: 1) }
        let files = plists
        return StartupScanner(
            fileSystem: fs,
            readFile: { url in
                guard let data = files[url.path] else { throw MissingFile() }
                return data
            },
            signatures: StubSignatures(byPath: signatures),
            locations: locations
        )
    }

    static let dump = """
    ========================
     Records for UID 0 : 00000000-0000-0000-0000-000000000000
    ========================

     ServiceManagement migrated: true
     SharedFileList migrated: true

     Items:

     #1:
                     UUID: 0A0A0A0A-1111-2222-3333-444444444444
                     Name: com.example.rootd.plist
           Developer Name: (null)
                     Type: legacy daemon (0x10010)
                    Flags: [  ] (0)
              Disposition: [enabled, allowed, visible, notified] (0xb)
               Identifier: 16.com.example.rootd
                      URL: file:///Library/LaunchDaemons/com.example.rootd.plist
          Executable Path: /usr/local/libexec/rootd
               Generation: 1

    ========================
     Records for UID 501 : 5D8E1B0A-6C2F-4E39-9B1A-0F2D3C4B5A69
    ========================

     ServiceManagement migrated: true
     SharedFileList migrated: true

     Items:

     #1:
                     UUID: 11111111-AAAA-BBBB-CCCC-000000000001
                     Name: Docker Inc
           Developer Name: Docker Inc
          Team Identifier: 9BNSXJN65R
                     Type: developer (0x20)
                    Flags: [  ] (0)
              Disposition: [enabled, allowed, visible, notified] (0xb)
               Identifier: Docker Inc
                      URL: (null)
               Generation: 0
        Embedded Item Identifiers:
           #1:                 16.com.docker.vmnetd
           #2:                 2.com.docker.docker
           #3:                 8.com.docker.helper

     #2:
                     UUID: 11111111-AAAA-BBBB-CCCC-000000000002
                     Name: Docker
           Developer Name: Docker Inc
          Team Identifier: 9BNSXJN65R
                     Type: app (0x2)
              Disposition: [enabled, allowed, visible, notified] (0xb)
               Identifier: 2.com.docker.docker
                      URL: file:///Applications/Docker.app/
        Bundle Identifier: com.docker.docker
        Parent Identifier: Docker Inc

     #3:
                     UUID: 11111111-AAAA-BBBB-CCCC-000000000003
                     Name: com.docker.vmnetd.plist
           Developer Name: Docker Inc
                     Type: legacy daemon (0x10010)
              Disposition: [disabled, allowed, visible, notified] (0xa)
               Identifier: 16.com.docker.vmnetd
                      URL: file:///Library/LaunchDaemons/com.docker.vmnetd.plist
          Executable Path: /Library/PrivilegedHelperTools/com.docker.vmnetd
        Parent Identifier: Docker Inc

     #4:
                     UUID: 11111111-AAAA-BBBB-CCCC-000000000004
                     Name: com.docker.helper
           Developer Name: Docker Inc
                     Type: agent (0x8)
              Disposition: [enabled, allowed, visible, notified] (0xb)
               Identifier: 8.com.docker.helper
                      URL: file:///Applications/Docker.app/Contents/Library/LaunchAgents/com.docker.helper.plist
        Bundle Identifier: com.docker.docker

    ========================
     Records for UID 502 : 6E9F2C1B-7D3A-4F4A-8C2B-1A3E4D5C6B7A
    ========================

     Items:

     #1:
                     UUID: 22222222-AAAA-BBBB-CCCC-000000000001
                     Name: Code
           Developer Name: Microsoft Corporation
                     Type: login item (0x4)
              Disposition: [disabled, allowed, visible, notified] (0xa)
               Identifier: 4.com.microsoft.VSCode
                      URL: file:///Applications/Visual%20Studio%20Code.app/
        Bundle Identifier: com.microsoft.VSCode
    """

    static let dockerHelperPlist = "/Applications/Docker.app/Contents/Library/LaunchAgents/com.docker.helper.plist"

    /// Launchd plists in all three folders plus BTM records for UID 501.
    static func fullScan() -> [StartupItem] {
        let plists: [String: Data] = [
            userAgents + "com.example.updater.plist": plist("""
            <key>Label</key><string>com.example.updater</string>
            <key>ProgramArguments</key><array><string>/Users/t/Library/Application Support/Example/updater</string><string>--daemon</string></array>
            <key>KeepAlive</key><true/>
            """),
            userAgents + "com.figma.agent.plist": plist("""
            <key>Label</key><string>com.figma.agent</string>
            <key>ProgramArguments</key><array><string>/Applications/Figma.app/Contents/MacOS/figma_agent</string><string>--launchd</string></array>
            <key>RunAtLoad</key><true/>
            <key>Disabled</key><true/>
            """),
            userAgents + "com.example.say.plist": plist("""
            <key>Label</key><string>com.example.say</string>
            <key>Program</key><string>say</string>
            <key>StartInterval</key><integer>3600</integer>
            <key>Disabled</key><true/>
            """),
            userAgents + "com.broken.plist": Data(#"<?xml version="1.0"?><plist version="1.0"><dict><key>Label</key>"#.utf8),
            globalAgents + "com.example.global.plist": plist("""
            <key>Label</key><string>com.example.global</string>
            <key>Program</key><string>/usr/local/bin/globald</string>
            <key>StartCalendarInterval</key><dict><key>Hour</key><integer>3</integer></dict>
            """),
            daemons + "com.docker.vmnetd.plist": plist("""
            <key>Label</key><string>com.docker.vmnetd</string>
            <key>Program</key><string>/Library/PrivilegedHelperTools/com.docker.vmnetd</string>
            <key>ProgramArguments</key><array><string>/Library/PrivilegedHelperTools/com.docker.vmnetd</string></array>
            <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
            """),
            daemons + "com.example.rootd.plist": plist("""
            <key>Label</key><string>com.example.rootd</string>
            <key>Program</key><string>/usr/local/libexec/rootd</string>
            <key>RunAtLoad</key><true/>
            """),
            dockerHelperPlist: plist("""
            <key>Label</key><string>com.docker.helper</string>
            <key>BundleProgram</key><string>Contents/MacOS/com.docker.helper</string>
            <key>AssociatedBundleIdentifiers</key><array><string>com.docker.docker</string></array>
            <key>RunAtLoad</key><true/>
            """),
        ]
        let scanner = makeScanner(
            plists: plists,
            directories: ["/Applications/Docker.app", "/Applications/Figma.app"],
            executables: [
                "/Applications/Figma.app/Contents/MacOS/figma_agent",
                "/Applications/Docker.app/Contents/MacOS/com.docker.helper",
                "/usr/local/bin/globald",
                "/Library/PrivilegedHelperTools/com.docker.vmnetd",
                "/usr/local/libexec/rootd",
            ],
            signatures: [
                "/Applications/Figma.app": SignatureInfo(signature: .notarized, developer: "Figma, Inc.", teamID: "T8RA8NE3B7"),
                "/Applications/Docker.app": SignatureInfo(signature: .notarized, developer: "Docker Inc", teamID: "9BNSXJN65R"),
            ]
        )
        let btm = BTMDumpParser.relevant(BTMDumpParser.parse(dump), uid: 501)
        return scanner.scan(
            userOverrides: ["com.figma.agent": false, "com.example.global": true, "com.docker.vmnetd": true, "com.example.rootd": false],
            systemOverrides: ["com.example.rootd": true],
            btm: btm
        )
    }

    static func item(_ label: String, in items: [StartupItem]) throws -> StartupItem {
        try #require(items.first(where: { $0.label == label }))
    }
}

// MARK: - Models

@Suite("Startup models")
struct StartupModelTests {
    @Test func scheduleText() {
        #expect(RunSchedule.atLoad.displayText(for: .daemon) == "At startup")
        #expect(RunSchedule.atLoad.displayText(for: .userAgent) == "At login")
        #expect(RunSchedule.always.displayText(for: .daemon) == "Always")
        #expect(RunSchedule.interval(7200).displayText(for: .userAgent) == "Every 2 hours")
        #expect(RunSchedule.intervalText(0) == "On schedule")
        #expect(RunSchedule.intervalText(3600) == "Every hour")
        #expect(RunSchedule.intervalText(86400) == "Every day")
        #expect(RunSchedule.intervalText(172_800) == "Every 2 days")
        #expect(RunSchedule.intervalText(300) == "Every 5 min")
        #expect(RunSchedule.intervalText(45) == "Every 45 s")
    }

    @Test func itemFlags() {
        let plistURL = URL(fileURLWithPath: "/Users/t/Library/LaunchAgents/com.x.plist")
        let user = StartupItem(name: "x", label: "com.x", kind: .userAgent, plistURL: plistURL)
        #expect(user.id == "userAgent:com.x")
        #expect(!user.managedBySystemSettings && user.canToggle && user.canRemove && user.isActive)
        #expect(user.section == .backgroundItems)

        let global = StartupItem(name: "g", label: "com.g", kind: .globalAgent, plistURL: plistURL)
        #expect(global.canToggle && !global.canRemove)

        let daemon = StartupItem(name: "d", label: "com.d", kind: .daemon, plistURL: plistURL, allowedInBackground: false)
        #expect(daemon.managedBySystemSettings && !daemon.canToggle && !daemon.isActive)
        #expect(daemon.requiresAdmin && daemon.section == .system)

        let login = StartupItem(name: "l", label: "com.l", kind: .loginItem, allowedInBackground: true)
        #expect(login.managedBySystemSettings && !login.canToggle && !login.canRemove)
        #expect(login.section == .loginItems && login.isActive)

        let service = StartupItem(name: "s", label: "com.s", kind: .appService, plistURL: plistURL)
        #expect(service.managedBySystemSettings && !service.canToggle && !service.canRemove)

        let broken = StartupItem(name: "b", label: "com.b", kind: .userAgent, plistURL: plistURL, isEnabled: false,
                                 executableState: .missing, problem: "Not a readable property list")
        #expect(broken.isBroken && !broken.isActive && !broken.canToggle)
        #expect(!user.isBroken)
    }
}

// MARK: - launchd plists

@Suite("Launchd plist")
struct LaunchdPlistTests {
    @Test func programArgumentsRunAtLoadAndDisabled() throws {
        let plist = try LaunchdPlist.parse(StartupFixture.plist("""
        <key>Label</key><string>com.figma.agent</string>
        <key>ProgramArguments</key><array><string>/Applications/Figma.app/Contents/MacOS/figma_agent</string><string>--launchd</string></array>
        <key>RunAtLoad</key><true/>
        <key>Disabled</key><true/>
        <key>AssociatedBundleIdentifiers</key><string>com.figma.Desktop</string>
        """))
        #expect(plist.label == "com.figma.agent")
        #expect(plist.executablePath == "/Applications/Figma.app/Contents/MacOS/figma_agent")
        #expect(plist.arguments == ["--launchd"])
        #expect(plist.runAtLoad && plist.disabled)
        #expect(plist.schedule == .atLoad)
        #expect(plist.associatedBundleIdentifiers == ["com.figma.Desktop"])
    }

    @Test func programWinsAndIntervalSchedule() throws {
        let plist = try LaunchdPlist.parse(StartupFixture.plist("""
        <key>Label</key><string>com.tool</string>
        <key>Program</key><string>/usr/local/bin/tool</string>
        <key>ProgramArguments</key><array><string>tool</string><string>-v</string></array>
        <key>StartInterval</key><integer>7200</integer>
        <key>RunAtLoad</key><true/>
        """))
        #expect(plist.executablePath == "/usr/local/bin/tool")
        #expect(plist.arguments == ["-v"])
        #expect(plist.startInterval == 7200)
        #expect(plist.schedule == .interval(7200))
        #expect(!plist.disabled)
    }

    @Test func keepAliveDictionaryAndOtherSchedules() throws {
        let keepAlive = try LaunchdPlist.parse(StartupFixture.plist("""
        <key>Label</key><string>a</string>
        <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
        <key>StartInterval</key><integer>60</integer>
        """))
        #expect(keepAlive.keepAlive)
        #expect(keepAlive.schedule == .always)

        let calendar = try LaunchdPlist.parse(StartupFixture.plist(
            "<key>StartCalendarInterval</key><dict><key>Hour</key><integer>3</integer></dict>"))
        #expect(calendar.schedule == .calendar)

        let watch = try LaunchdPlist.parse(StartupFixture.plist(
            "<key>WatchPaths</key><array><string>/tmp/x</string></array>"))
        #expect(watch.hasOnDemandTriggers)
        #expect(watch.schedule == .onDemand)
        #expect(watch.executablePath == nil)
    }

    @Test func rejectsNonDictionaryAndGarbage() {
        let array = Data(#"<?xml version="1.0"?><plist version="1.0"><array><string>x</string></array></plist>"#.utf8)
        #expect(throws: LaunchdPlist.ParseError.notADictionary) { try LaunchdPlist.parse(array) }
        let truncated = Data(#"<?xml version="1.0"?><plist version="1.0"><dict><key>Label</key>"#.utf8)
        #expect(throws: LaunchdPlist.ParseError.self) { try LaunchdPlist.parse(truncated) }
    }

    @Test func launchctlDisabledBothFormsIgnoringLoginItemAssociations() {
        let output = """
        disabled services = {
        \t"com.figma.agent" => disabled
        \t"com.example.on" => enabled
        \t"com.apple.old" => true
        \t"com.apple.older" => false
        }

        login item associations = {
        \t"com.docker.helper" => disabled
        \t"com.x.helper" => "com.x"
        }
        """
        let result = LaunchctlDisabledParser.parse(output)
        #expect(result == ["com.figma.agent": true, "com.example.on": false, "com.apple.old": true, "com.apple.older": false])
        #expect(result["com.docker.helper"] == nil)
    }

    @Test func codeLocation() {
        let exe = URL(fileURLWithPath: "/Applications/Docker.app/Contents/MacOS/Docker")
        #expect(CodeLocation.signingTarget(for: exe).path == "/Applications/Docker.app")
        let tool = URL(fileURLWithPath: "/usr/local/bin/tool")
        #expect(CodeLocation.signingTarget(for: tool).path == "/usr/local/bin/tool")
        let nested = URL(fileURLWithPath: "/Applications/Foo.app/Contents/Library/LoginItems/Helper.app/Contents/MacOS/Helper")
        #expect(CodeLocation.signingTarget(for: nested).path == "/Applications/Foo.app/Contents/Library/LoginItems/Helper.app")
        #expect(CodeLocation.enclosingApp(of: nested)?.path == "/Applications/Foo.app")
        #expect(CodeLocation.enclosingApp(of: tool) == nil)
    }
}

// MARK: - BTM

@Suite("BTM dump parser")
struct BTMDumpParserTests {
    @Test func parsesSectionsAndItems() throws {
        let records = BTMDumpParser.parse(StartupFixture.dump)
        // Embedded "#1: 16.com..." lines must not start records: 1 + 4 + 1.
        #expect(records.count == 6)
        #expect(records.map(\.uid) == [0, 501, 501, 501, 501, 502])

        let developer = records[1]
        #expect(developer.type == "developer")
        #expect(developer.identifier == "Docker Inc")
        #expect(developer.teamIdentifier == "9BNSXJN65R")
        #expect(developer.url == nil)
        #expect(developer.category == .other)

        let app = records[2]
        #expect(app.name == "Docker")
        #expect(app.type == "app")
        #expect(app.disposition == ["enabled", "allowed", "visible", "notified"])
        #expect(app.isAllowed == true)
        #expect(app.url?.path == "/Applications/Docker.app")
        #expect(app.bundleIdentifier == "com.docker.docker")
        #expect(app.parentIdentifier == "Docker Inc")
        #expect(app.category == .loginItem)

        let vmnetd = records[3]
        #expect(vmnetd.category == .legacyDaemon)
        #expect(vmnetd.isAllowed == false)
        #expect(vmnetd.executablePath == "/Library/PrivilegedHelperTools/com.docker.vmnetd")

        #expect(records[4].category == .appAgent)
        #expect(records[0].developerName == nil)

        let code = records[5]
        #expect(code.url?.path == "/Applications/Visual Studio Code.app")
        #expect(code.category == .loginItem)
    }

    @Test func categoriesAndDisposition() {
        let cases: [(String, BTMRecord.Category)] = [
            ("legacy agent", .legacyAgent), ("legacy daemon", .legacyDaemon), ("agent", .appAgent),
            ("daemon", .appDaemon), ("login item", .loginItem), ("app", .loginItem),
            ("developer", .other), ("curated", .other), ("quicklook", .other), ("something new", .other),
        ]
        for (type, category) in cases {
            #expect(BTMRecord(type: type).category == category, "\(type)")
        }
        #expect(BTMDumpParser.stripFlags("legacy agent (0x10008)") == "legacy agent")
        #expect(BTMDumpParser.parseDisposition("[disabled, allowed] (0x2)") == ["disabled", "allowed"])
        #expect(BTMDumpParser.parseDisposition("enabled, allowed (0x3)") == ["enabled", "allowed"])
        #expect(BTMRecord(disposition: ["disallowed", "visible"]).isAllowed == false)
        #expect(BTMRecord(disposition: ["Enabled"]).isAllowed == true)
        #expect(BTMRecord(disposition: ["visible"]).isAllowed == nil)
        #expect(BTMDumpParser.parseURL("/Library/LaunchAgents/x.plist")?.isFileURL == true)
    }

    @Test func relevantFiltersByUIDAndDedupes() {
        let shared = URL(fileURLWithPath: "/Library/LaunchDaemons/x.plist")
        let records = [
            BTMRecord(uid: 501, identifier: "a"),
            BTMRecord(uid: 501, identifier: "a"),
            BTMRecord(uid: 502, identifier: "b"),
            BTMRecord(uid: 0, identifier: "c"),
            BTMRecord(uid: nil, uuid: "U-1"),
            BTMRecord(uid: 501, url: shared),
            BTMRecord(uid: 0, url: shared),
        ]
        let result = BTMDumpParser.relevant(records, uid: 501)
        #expect(result.map { $0.identifier ?? $0.uuid ?? $0.url?.path } == ["a", "c", "U-1", shared.path])
    }

    @Test func userIDPathsBecomeHomePaths() {
        // sfltool writes "/Users/<uid>/..." for paths in the home folder.
        let home = URL(fileURLWithPath: "/Users/alex")
        let records = [
            BTMRecord(uid: 501, identifier: "app", url: URL(fileURLWithPath: "/Users/501/Library/Application Support/Google/GoogleUpdater/1.0/GoogleUpdater.app")),
            BTMRecord(uid: 501, identifier: "agent", url: URL(fileURLWithPath: "/Users/501/Library/LaunchAgents/com.google.wake.plist"),
                      executablePath: "/Users/501/Library/Google/Updater"),
            BTMRecord(uid: 501, identifier: "other", url: URL(fileURLWithPath: "/Users/5011/x.app")),
            BTMRecord(uid: 0, identifier: "system", url: URL(fileURLWithPath: "/Library/LaunchDaemons/x.plist")),
        ]
        let result = BTMDumpParser.relevant(records, uid: 501, home: home)
        #expect(result[0].url?.path == "/Users/alex/Library/Application Support/Google/GoogleUpdater/1.0/GoogleUpdater.app")
        #expect(result[1].url?.path == "/Users/alex/Library/LaunchAgents/com.google.wake.plist")
        #expect(result[1].executablePath == "/Users/alex/Library/Google/Updater")
        #expect(result[2].url?.path == "/Users/5011/x.app")
        #expect(result[3].url?.path == "/Library/LaunchDaemons/x.plist")
        // Without a home folder the paths stay as written.
        #expect(BTMDumpParser.relevant(records, uid: 501)[0].url?.path.hasPrefix("/Users/501/") == true)
    }

    @Test func garbageReturnsEmpty() {
        #expect(BTMDumpParser.parse("").isEmpty)
        #expect(BTMDumpParser.parse("sfltool: command not found\n#1:\nno colon here\n====\n#x:").isEmpty)
        #expect(BTMDumpParser.parse("Name: orphan\nRecords for UID abc\n #1:\n   Generation: 3").isEmpty)
    }
}

// MARK: - Scanner

@Suite("Startup scanner")
struct StartupScannerTests {
    @Test func brokenAndRelativeExecutables() throws {
        let items = StartupFixture.fullScan()
        let updater = try StartupFixture.item("com.example.updater", in: items)
        #expect(updater.executableState == .missing && updater.isBroken)
        #expect(updater.executableURL?.path == "/Users/t/Library/Application Support/Example/updater")
        #expect(updater.signature.signature == .unknown)
        #expect(updater.schedule == .always && updater.arguments == ["--daemon"])

        let say = try StartupFixture.item("com.example.say", in: items)
        #expect(say.executableState == .unknown && !say.isBroken)
        #expect(say.executableURL == nil)
        #expect(say.schedule == .interval(3600))
        #expect(!say.isEnabled) // plist Disabled, no override

        let global = try StartupFixture.item("com.example.global", in: items)
        #expect(global.kind == .globalAgent && global.executableState == .present)
        #expect(global.signature.signature == .unsigned)
        #expect(global.schedule == .calendar)
    }

    @Test func overridesAndSignatures() throws {
        let items = StartupFixture.fullScan()
        let figma = try StartupFixture.item("com.figma.agent", in: items)
        #expect(figma.isEnabled) // override false wins over plist Disabled
        #expect(figma.name == "Figma")
        #expect(figma.appURL?.path == "/Applications/Figma.app")
        #expect(figma.signature.signature == .notarized)
        #expect(figma.developer == "Figma, Inc.")
        #expect(figma.arguments == ["--launchd"] && figma.canToggle && figma.canRemove)

        let global = try StartupFixture.item("com.example.global", in: items)
        #expect(!global.isEnabled) // user override true disables it

        // Daemons read systemOverrides only.
        let rootd = try StartupFixture.item("com.example.rootd", in: items)
        #expect(!rootd.isEnabled)
        #expect(rootd.runsAtText == "At startup")
        #expect(rootd.allowedInBackground == true) // UID 0 BTM record is relevant
        let vmnetd = try StartupFixture.item("com.docker.vmnetd", in: items)
        #expect(vmnetd.isEnabled)
    }

    @Test func legacyBTMRecordAttaches() throws {
        let vmnetd = try StartupFixture.item("com.docker.vmnetd", in: StartupFixture.fullScan())
        #expect(vmnetd.kind == .daemon)
        #expect(vmnetd.developer == "Docker Inc")
        #expect(vmnetd.allowedInBackground == false)
        #expect(vmnetd.managedBySystemSettings && !vmnetd.canToggle && !vmnetd.isActive)
        #expect(vmnetd.schedule == .always)
    }

    @Test func nestedUpdaterGetsItsOwnName() {
        let url = URL(fileURLWithPath: "/Library/Application Support/Logi/agent.app/Contents/Frameworks/updater.app/Contents/MacOS/updater")
        #expect(CodeLocation.innermostApp(of: url)?.lastPathComponent == "updater.app")
        #expect(CodeLocation.enclosingApp(of: url)?.lastPathComponent == "agent.app")
        #expect(CodeLocation.innermostApp(of: URL(fileURLWithPath: "/usr/local/bin/tool")) == nil)
    }

    @Test func btmLoginItemAndAppService() throws {
        let items = StartupFixture.fullScan()
        let login = try StartupFixture.item("com.docker.docker", in: items)
        #expect(login.kind == .loginItem && login.id == "loginItem:com.docker.docker")
        #expect(login.name == "Docker" && login.schedule == .atLogin)
        #expect(login.appURL?.path == "/Applications/Docker.app")
        #expect(login.executableState == .present && login.signature.signature == .notarized)
        #expect(login.allowedInBackground == true && login.developer == "Docker Inc")

        let helper = try StartupFixture.item("com.docker.helper", in: items)
        #expect(helper.kind == .appService && helper.name == "Docker")
        #expect(helper.plistURL?.path == StartupFixture.dockerHelperPlist)
        #expect(helper.executableURL?.path == "/Applications/Docker.app/Contents/MacOS/com.docker.helper")
        #expect(helper.executableState == .present && helper.schedule == .atLoad)
        #expect(helper.bundleIdentifier == "com.docker.docker")
        #expect(helper.managedBySystemSettings && !helper.canToggle && !helper.canRemove)

        // UID 502 login item and the developer grouping record are not listed.
        #expect(!items.contains { $0.label == "com.microsoft.VSCode" || $0.label == "Docker Inc" })
    }

    @Test func unparsablePlistIsStillListed() throws {
        let broken = try StartupFixture.item("com.broken", in: StartupFixture.fullScan())
        #expect(broken.problem != nil)
        #expect(broken.name == "com.broken" && broken.kind == .userAgent)
        #expect(broken.plistURL?.path == StartupFixture.userAgents + "com.broken.plist")
        #expect(!broken.canToggle && broken.canRemove)
    }

    @Test func sortedBySectionThenName() {
        let items = StartupFixture.fullScan()
        #expect(items.map(\.label) == [
            "com.docker.docker",
            "com.broken", "com.example.global", "com.example.say", "com.example.updater", "com.docker.helper", "com.figma.agent",
            "com.docker.vmnetd", "com.example.rootd",
        ])
        #expect(Set(items.map(\.id)).count == items.count)
    }

    @Test func duplicateLabelsGetDistinctIDs() {
        let body = StartupFixture.plist("<key>Label</key><string>com.dup</string><key>Program</key><string>/opt/dup</string>")
        let scanner = StartupFixture.makeScanner(plists: [
            StartupFixture.userAgents + "com.dup.plist": body,
            StartupFixture.userAgents + "com.dup.copy.plist": body,
        ])
        let items = scanner.scan(userOverrides: [:], systemOverrides: [:], btm: [])
        #expect(items.count == 2)
        #expect(items.allSatisfy { $0.label == "com.dup" })
        #expect(Set(items.map(\.id)).count == 2)
        #expect(items.contains { $0.id == "userAgent:com.dup" })
    }

    @Test func standardLocations() {
        let dirs = StartupScanner.standardLocations(home: URL(fileURLWithPath: "/Users/t", isDirectory: true))
        #expect(dirs.map(\.directory.path) == ["/Users/t/Library/LaunchAgents", "/Library/LaunchAgents", "/Library/LaunchDaemons"])
        #expect(dirs.map(\.kind) == [.userAgent, .globalAgent, .daemon])
    }
}

// MARK: - Demo service

@Suite("Demo launch item service")
struct DemoLaunchItemServiceTests {
    @Test func togglesAgentsButNotLoginItems() async throws {
        let service = DemoLaunchItemService(home: "/Users/t")
        let items = await service.scan(btm: [])
        let figma = try #require(items.first(where: { $0.label == "com.figma.agent" }))
        #expect(!figma.isEnabled && figma.canToggle)

        try await service.setEnabled(true, item: figma)
        let after = await service.scan(btm: [])
        #expect(after.first(where: { $0.id == figma.id })?.isEnabled == true)

        let docker = try #require(after.first(where: { $0.kind == .loginItem }))
        await #expect(throws: StartupItemError.notToggleable("Managed in System Settings")) {
            try await service.setEnabled(false, item: docker)
        }
    }
}
