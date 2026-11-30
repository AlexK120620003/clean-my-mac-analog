import Foundation
import Testing
@testable import CleanCoreKit

/// Records tccutil launches; fails for the identifiers in `failing`.
private final class TCCUtilRecorder: ProcessRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var _launches: [[String]] = []
    let failing: Set<String>

    init(failing: Set<String> = []) {
        self.failing = failing
    }

    var launches: [[String]] { lock.withLock { _launches } }

    func run(_ executable: String, _ arguments: [String]) async throws -> ProcessResult {
        lock.withLock { _launches.append([executable] + arguments) }
        if let id = arguments.last, failing.contains(id) {
            return ProcessResult(status: 64, output: "tccutil: No such bundle identifier \"\(id)\"\n")
        }
        return ProcessResult(status: 0, output: "")
    }
}

@Suite("App Permissions")
struct AppPermissionsTests {
    private func service(runner: ProcessRunning = TCCUtilRecorder(), privileged: PrivilegedRunner = SimulatedPrivilegedRunner(),
                         log: OperationLogging? = nil) -> TCCPermissions {
        TCCPermissions(reader: PrivacyDemo.TCCReader(), processRunner: runner, privileged: privileged,
                       log: log, home: URL(fileURLWithPath: "/Users/alex"))
    }

    private var apps: [TCCAppPermissions] { service().snapshot().apps }

    private func app(_ client: String) throws -> TCCAppPermissions {
        try #require(apps.first { $0.client == client })
    }

    @Test func groupsDecisionsByApp() throws {
        let zoom = try app("us.zoom.xos")
        // Catalog order across both databases: Camera, Microphone, then Screen Recording (system).
        #expect(zoom.entries.map(\.service.title) == ["Camera", "Microphone", "Screen Recording"])
        #expect(Set(zoom.entries.map(\.scope)) == [.user, .system])
        #expect(zoom.grantedSensitive.map(\.title) == ["Camera", "Microphone", "Screen Recording"])
        #expect(zoom.lastModified != nil)
        #expect(Set(apps.map(\.client)).count == apps.count)
    }

    @Test func deniedDecisionsDoNotCountAsAccess() throws {
        let chrome = try app("com.google.Chrome")
        #expect(chrome.entries.count == 2)
        #expect(chrome.granted.map(\.service.title) == ["Microphone"])
        let docker = try app("com.docker.docker")
        #expect(docker.granted.isEmpty)
        #expect(docker.grantedSensitive.isEmpty)
    }

    @Test func pathClientsAndAutomation() throws {
        let skhd = try app("/usr/local/bin/skhd")
        #expect(skhd.clientIsPath)
        #expect(skhd.entries.allSatisfy { !$0.canReset })
        let terminal = try app("com.apple.Terminal")
        #expect(terminal.entries.map(\.service.title) == ["Full Disk Access", "Automation"])
        #expect(terminal.entries.last?.indirectObject == "com.apple.systemevents")
        #expect(!TCCServiceInfo.info(for: "kTCCServiceAppleEvents").isSensitive)
        #expect(TCCServiceInfo.info(for: "kTCCServiceScreenCapture").isSensitive)
    }

    @Test func queryFiltersSearchesAndSortsByName() throws {
        let names = ["us.zoom.xos": "zoom.us", "com.google.Chrome": "Google Chrome", "com.docker.docker": "Docker"]
        let name = { (a: TCCAppPermissions) in names[a.client] ?? a.client }
        let installed = { (a: TCCAppPermissions) in a.client != "com.skype.skype" }

        let all = AppPermissionsQuery().apply(apps, name: name, isInstalled: installed)
        #expect(all.count == apps.count)
        let order = all.map(name)
        #expect(try #require(order.firstIndex(of: "Docker")) < #require(order.firstIndex(of: "Google Chrome")))
        #expect(try #require(order.firstIndex(of: "Google Chrome")) < #require(order.firstIndex(of: "zoom.us")))
        #expect(all.last?.client == "com.skype.skype")

        let granted = AppPermissionsQuery(filter: .granted).apply(apps, name: name, isInstalled: installed)
        #expect(!granted.contains { $0.client == "com.docker.docker" })

        let gone = AppPermissionsQuery(filter: .notInstalled).apply(apps, name: name, isInstalled: installed)
        #expect(gone.map(\.client) == ["com.skype.skype"])

        let byName = AppPermissionsQuery(search: "zoom").apply(apps, name: name, isInstalled: installed)
        #expect(byName.map(\.client) == ["us.zoom.xos"])
        let byService = AppPermissionsQuery(search: "screen rec").apply(apps, name: name, isInstalled: installed)
        #expect(Set(byService.map(\.client)) == ["us.zoom.xos", "com.figma.Desktop", "pl.maketheweb.cleanshotx"])
    }

    @Test func hiddenPanesLinkToWhatCouldNotBeRead() {
        let readable = service().snapshot()
        #expect(readable.hiddenPanes.isEmpty)

        // macOS 27 hides the user's database even with Full Disk Access.
        let rows = PrivacyDemo.TCCReader()
        struct UserHidden: TCCDatabaseReading {
            let inner: PrivacyDemo.TCCReader
            func rows(in database: URL) throws -> [TCCRow] {
                if database.path.hasPrefix("/Library/") { return try inner.rows(in: database) }
                throw TCCReadError.noAccess
            }
        }
        let snapshot = TCCPermissions(reader: UserHidden(inner: rows), processRunner: TCCUtilRecorder(), privileged: SimulatedPrivilegedRunner(),
                                      log: nil, home: URL(fileURLWithPath: "/Users/alex")).snapshot()
        let titles = snapshot.hiddenPanes.map(\.title)
        #expect(Array(titles.prefix(2)) == ["Camera", "Microphone"])
        #expect(titles.filter { $0 == "Files and Folders" }.count == 1)
        #expect(!titles.contains("Screen Recording"))
        #expect(!titles.contains("Accessibility"))
        #expect(snapshot.hiddenPanes.allSatisfy { !$0.isSystemWide })
    }

    @Test func resetPlanCollapsesAutomationTargets() {
        let entry = { (target: String) in
            TCCEntry(service: .info(for: "kTCCServiceAppleEvents"), client: "com.apple.Terminal", clientIsPath: false,
                     authorization: .allowed, scope: .user, lastModified: nil, indirectObject: target)
        }
        let plan = TCCPermissions.resetPlan([entry("com.apple.finder"), entry("com.apple.systemevents")])
        #expect(plan.count == 1)
    }

    @Test func resetAllRunsSystemInOnePromptThenUser() async throws {
        let runner = TCCUtilRecorder()
        let privileged = SimulatedPrivilegedRunner()
        let log = InMemoryOperationLog()
        let zoom = try app("us.zoom.xos")
        let outcome = try await service(runner: runner, privileged: privileged, log: log).reset(zoom.entries, dryRun: false)
        #expect(privileged.calls.count == 1)
        #expect(privileged.calls[0].commands.map(\.shellLine) == ["/usr/bin/tccutil reset ScreenCapture us.zoom.xos"])
        #expect(runner.launches == [["/usr/bin/tccutil", "reset", "Camera", "us.zoom.xos"],
                                    ["/usr/bin/tccutil", "reset", "Microphone", "us.zoom.xos"]])
        #expect(outcome.reset.count == 3 && outcome.failed.isEmpty)
        #expect(try log.readAll().first?.succeededCount == 3)
    }

    @Test func dryRunRunsNothing() async throws {
        let runner = TCCUtilRecorder()
        let privileged = SimulatedPrivilegedRunner()
        let outcome = try await service(runner: runner, privileged: privileged).reset(try app("us.zoom.xos").entries, dryRun: true)
        #expect(outcome.dryRun)
        #expect(outcome.commands.count == 3)
        #expect(runner.launches.isEmpty && privileged.calls.isEmpty)
    }

    @Test func oneFailureDoesNotStopTheRest() async throws {
        let runner = TCCUtilRecorder(failing: ["com.skype.skype"])
        let entries = try app("com.skype.skype").entries + app("ru.keepcoder.Telegram").entries
        let outcome = try await service(runner: runner).reset(entries, dryRun: false)
        #expect(outcome.failed.map(\.entry.client) == ["com.skype.skype"])
        #expect(outcome.failed.first?.message.contains("No such bundle identifier") == true)
        #expect(outcome.reset.map(\.client) == ["ru.keepcoder.Telegram", "ru.keepcoder.Telegram"])
    }

    @Test func cancelledPromptStopsEverything() async throws {
        let runner = TCCUtilRecorder()
        await #expect(throws: TCCResetError.cancelled) {
            try await service(runner: runner, privileged: SimulatedPrivilegedRunner(behaviour: .cancel)).reset(try app("us.zoom.xos").entries, dryRun: false)
        }
        #expect(runner.launches.isEmpty)
    }
}
