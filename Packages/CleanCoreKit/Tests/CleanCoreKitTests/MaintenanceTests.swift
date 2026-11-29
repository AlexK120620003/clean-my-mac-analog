import Foundation
import Testing
@testable import CleanCoreKit

/// Records process launches and answers with a fixed result.
private final class FakeProcessRunner: ProcessRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var _launches: [(String, [String])] = []
    let result: ProcessResult

    init(result: ProcessResult) {
        self.result = result
    }

    var launches: [(String, [String])] {
        lock.lock(); defer { lock.unlock() }
        return _launches
    }

    func run(_ executable: String, _ arguments: [String]) async throws -> ProcessResult {
        lock.withLock { _launches.append((executable, arguments)) }
        return result
    }
}

@Suite("PrivilegedCommand")
struct PrivilegedCommandTests {
    @Test func everyCommandUsesAnAbsoluteAllowlistedExecutable() throws {
        let thin = try PrivilegedCommand.thinLocalSnapshots(bytes: 1_000, urgency: 4)
        let deleteOne = try PrivilegedCommand.deleteLocalSnapshot(date: "2026-11-28-101530")
        let reset = try PrivilegedCommand.resetUserPermissions(uid: 501)
        let commands: [PrivilegedCommand] = [
            .flushDirectoryCache, .restartMDNSResponder, .reindexSpotlight, .deleteAllLocalSnapshots,
            .purgeMemory, .periodicAll, thin, deleteOne, reset,
        ]
        for command in commands {
            #expect(command.executable.rawValue.hasPrefix("/"))
            #expect(PrivilegedCommand.Executable.allCases.contains(command.executable))
        }
    }

    @Test func validatesArguments() {
        #expect(throws: PrivilegedCommandError.self) { try PrivilegedCommand.thinLocalSnapshots(bytes: 0, urgency: 4) }
        #expect(throws: PrivilegedCommandError.self) { try PrivilegedCommand.thinLocalSnapshots(bytes: 10, urgency: 5) }
        #expect(throws: PrivilegedCommandError.self) { try PrivilegedCommand.deleteLocalSnapshot(date: "/") }
        #expect(throws: PrivilegedCommandError.self) { try PrivilegedCommand.deleteLocalSnapshot(date: "2026-11-28-101530; rm -rf /") }
        #expect(throws: PrivilegedCommandError.self) { try PrivilegedCommand.deleteLocalSnapshot(date: "2026-11-28-10153x") }
        #expect(throws: PrivilegedCommandError.self) { try PrivilegedCommand.resetUserPermissions(uid: 0) }
    }

    @Test func displayAndShellForms() throws {
        #expect(PrivilegedCommand.restartMDNSResponder.description == "killall -HUP mDNSResponder")
        #expect(PrivilegedCommand.reindexSpotlight.shellLine == "/usr/bin/mdutil -E /")
        let thin = try PrivilegedCommand.thinLocalSnapshots(bytes: 42, urgency: 2)
        #expect(thin.description == "tmutil thinlocalsnapshots / 42 2")
    }

    @Test func shellQuoting() {
        #expect(ShellQuoting.quote("-flushcache") == "-flushcache")
        #expect(ShellQuoting.quote("") == "''")
        #expect(ShellQuoting.quote("a b") == "'a b'")
        #expect(ShellQuoting.quote("it's") == "'it'\\''s'")
        #expect(ShellQuoting.quote("$(id -u)") == "'$(id -u)'")
        #expect(ShellQuoting.quote("x;y") == "'x;y'")
    }

    @Test func appleScriptQuoting() {
        #expect(AppleScriptQuoting.string(#"say "hi" \ bye"#) == #""say \"hi\" \\ bye""#)
    }
}

@Suite("OsascriptPrivilegedRunner")
struct OsascriptRunnerTests {
    @Test func buildsOneBatchWithPromptAndMergedStderr() {
        let script = OsascriptPrivilegedRunner.appleScript(
            for: [.flushDirectoryCache, .restartMDNSResponder], prompt: #"CleanAnalog wants to "flush" DNS."#)
        #expect(script == #"do shell script "/usr/bin/dscacheutil -flushcache 2>&1 && /usr/bin/killall -HUP mDNSResponder 2>&1" with prompt "CleanAnalog wants to \"flush\" DNS." with administrator privileges without altering line endings"#)
    }

    @Test func runsOsascriptWithoutAShell() async throws {
        let fake = FakeProcessRunner(result: ProcessResult(status: 0, output: "done\n"))
        let runner = OsascriptPrivilegedRunner(processRunner: fake)
        let output = try await runner.run([.reindexSpotlight], prompt: "p")
        #expect(output.text == "done")
        #expect(fake.launches.count == 1)
        #expect(fake.launches[0].0 == "/usr/bin/osascript")
        #expect(fake.launches[0].1.first == "-e")
        #expect(fake.launches[0].1.count == 2)
    }

    @Test func emptyBatchDoesNotPrompt() async throws {
        let fake = FakeProcessRunner(result: ProcessResult(status: 0, output: ""))
        _ = try await OsascriptPrivilegedRunner(processRunner: fake).run([], prompt: "p")
        #expect(fake.launches.isEmpty)
    }

    @Test func mapsUserCancel() async {
        let fake = FakeProcessRunner(result: ProcessResult(status: 1, output: "0:180: execution error: User canceled. (-128)\n"))
        await #expect(throws: PrivilegedRunnerError.cancelled) {
            try await OsascriptPrivilegedRunner(processRunner: fake).run([.purgeMemory], prompt: "p")
        }
    }

    @Test func parsesCommandFailures() {
        #expect(OsascriptPrivilegedRunner.parseError("0:212: execution error: No such process (1)\n")
            == .failed(status: 1, output: "No such process"))
        #expect(OsascriptPrivilegedRunner.parseError("0:212: execution error: line one\rline (two) (64)")
            == .failed(status: 64, output: "line one\nline (two)"))
        #expect(OsascriptPrivilegedRunner.parseError("garbage") == .failed(status: 1, output: "garbage"))
    }
}

@Suite("Local snapshots")
struct LocalSnapshotTests {
    @Test func parsesBothTmutilFormats() {
        let listing = """
        Snapshots for disk /:
        com.apple.TimeMachine.2026-11-28-101530.local
        com.apple.TimeMachine.2026-11-24-091512.local
        com.apple.os.update-ABCDEF
        """
        #expect(LocalSnapshot.parse(listing).map(\.dateString) == ["2026-11-24-091512", "2026-11-28-101530"])
        let dates = "Snapshot dates for disk /:\n2026-11-28-101530\n2026-11-28-101530\n"
        #expect(LocalSnapshot.parse(dates).map(\.dateString) == ["2026-11-28-101530"])
        #expect(LocalSnapshot.parse("").isEmpty)
    }

    @Test func parsesDate() throws {
        let date = try #require(LocalSnapshot(dateString: "2026-11-28-101530")?.date)
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        #expect(parts.year == 2026 && parts.month == 11 && parts.day == 28)
        #expect(parts.hour == 10 && parts.minute == 15 && parts.second == 30)
    }
}

@Suite("Maintenance service")
struct MaintenanceServiceTests {
    let home = "/Users/t"

    private func makeService(
        runner: PrivilegedRunner = SimulatedPrivilegedRunner(),
        fs: InMemoryFileSystem? = nil,
        log: OperationLogging? = nil,
        store: MaintenanceRunStore = InMemoryMaintenanceRunStore(),
        mailRunning: Bool = false
    ) -> (DefaultMaintenanceService, InMemoryFileSystem) {
        let fs = fs ?? InMemoryFileSystem(home: home)
        let service = DefaultMaintenanceService(
            runner: runner, processRunner: SimulatedProcessRunner(), fileSystem: fs, operations: fs, log: log,
            store: store, userID: 501, isAppRunning: { _ in mailRunning },
            clock: { Date(timeIntervalSince1970: 1_800_000_000) }
        )
        return (service, fs)
    }

    @Test func catalogCoversEveryTaskOnce() {
        #expect(Set(MaintenanceTask.catalog.map(\.id)) == Set(MaintenanceTaskID.allCases))
        #expect(MaintenanceTask.catalog.count == MaintenanceTaskID.allCases.count)
    }

    @Test func everyAdminTaskHasCommandsAndNoOtherDoes() throws {
        let (service, _) = makeService()
        for task in MaintenanceTask.catalog {
            let commands = try service.commands(for: task.id)
            #expect(commands.isEmpty == !task.requiresAdmin, "\(task.id)")
            #expect(!service.commandPreview(for: task.id).isEmpty)
        }
    }

    @Test func runsFlushDNSInOneBatchAndRecordsLastRun() async {
        let runner = SimulatedPrivilegedRunner()
        let store = InMemoryMaintenanceRunStore()
        let (service, _) = makeService(runner: runner, store: store)
        let run = await service.run(.flushDNS, dryRun: false)
        #expect(run.outcome == .succeeded)
        #expect(run.commands == ["dscacheutil -flushcache", "killall -HUP mDNSResponder"])
        #expect(runner.calls.count == 1)
        #expect(runner.calls[0].prompt.contains("DNS"))
        #expect(store.load()[.flushDNS] == Date(timeIntervalSince1970: 1_800_000_000))
    }

    @Test func dryRunStopsEveryTask() async {
        let runner = SimulatedPrivilegedRunner()
        let store = InMemoryMaintenanceRunStore()
        let (service, _) = makeService(runner: runner, store: store)
        for id in [MaintenanceTaskID.flushDNS, .reindexSpotlight, .freeRAM, .freePurgeable, .resetPermissions, .periodic] {
            let run = await service.run(id, dryRun: true)
            #expect(run.outcome == .dryRun, "\(id)")
        }
        #expect(runner.calls.isEmpty)
        #expect(store.load().isEmpty)
    }

    @Test func dryRunStopsDataRemovingTasks() async {
        let runner = SimulatedPrivilegedRunner()
        let store = InMemoryMaintenanceRunStore()
        let (service, _) = makeService(runner: runner, store: store)
        let run = await service.run(.thinSnapshots, dryRun: true)
        #expect(run.outcome == .dryRun)
        #expect(run.commands == ["tmutil deletelocalsnapshots /"])
        #expect(runner.calls.isEmpty)
        #expect(store.load().isEmpty)
    }

    @Test func cancelAndFailureAreReportedAndNotRecorded() async {
        let store = InMemoryMaintenanceRunStore()
        let log = InMemoryOperationLog()
        let (cancelling, _) = makeService(runner: SimulatedPrivilegedRunner(behaviour: .cancel), store: store)
        #expect(await cancelling.run(.reindexSpotlight, dryRun: false).outcome == .cancelled)

        let (failing, _) = makeService(runner: SimulatedPrivilegedRunner(behaviour: .fail(status: 1, output: "boom")), log: log, store: store)
        let run = await failing.run(.thinSnapshots, dryRun: false)
        #expect(run.outcome == .failed("Exit code 1"))
        #expect(run.output == "boom")
        #expect(store.load().isEmpty)
        // Data-removing tasks are logged to History, failures too.
        let records = (try? log.readAll()) ?? []
        #expect(records.count == 1)
        #expect(records.first?.module == .maintenance)
        #expect(records.first?.failedCount == 1)
    }

    @Test func listsAndDeletesSingleSnapshot() async throws {
        let runner = SimulatedPrivilegedRunner()
        let log = InMemoryOperationLog()
        let store = InMemoryMaintenanceRunStore()
        let (service, _) = makeService(runner: runner, log: log, store: store)
        let snapshots = try await service.localSnapshots()
        #expect(snapshots.count == 6)
        let run = await service.deleteSnapshot(snapshots[0], dryRun: false)
        #expect(run.outcome == .succeeded)
        let expected = try PrivilegedCommand.deleteLocalSnapshot(date: "2026-11-24-091512")
        #expect(runner.calls.first?.commands == [expected])
        #expect((try? log.readAll())?.count == 1)
        // A single snapshot is not the whole task.
        #expect(store.load()[.thinSnapshots] == nil)
    }

    @Test func mailNeedsMailClosed() async {
        let (service, _) = makeService(mailRunning: true)
        #expect(await service.run(.speedUpMail, dryRun: false).outcome == .blocked("Quit Mail first."))
    }

    @Test func mailWithoutAccessOrIndexIsBlocked() async {
        let locked = InMemoryFileSystem(home: home)
        locked.addDirectory(home + "/Library/Mail", readable: false)
        let (service, _) = makeService(fs: locked)
        guard case let .blocked(text) = await service.run(.speedUpMail, dryRun: false).outcome else {
            Issue.record("expected blocked"); return
        }
        #expect(text.contains("Full Disk Access"))

        let empty = InMemoryFileSystem(home: home)
        empty.addDirectory(home + "/Library/Mail/V10/MailData")
        let (service2, _) = makeService(fs: empty)
        guard case let .blocked(text2) = await service2.run(.speedUpMail, dryRun: false).outcome else {
            Issue.record("expected blocked"); return
        }
        #expect(text2.contains("No Mail index"))
    }

    @Test func mailIndexGoesToTrashThroughSafeRemover() async {
        let fs = InMemoryFileSystem(home: home)
        fs.addFile(home + "/Library/Mail/V10/MailData/Envelope Index", size: 500_000_000)
        fs.addFile(home + "/Library/Mail/V10/MailData/Envelope Index-wal", size: 10_000_000)
        fs.addFile(home + "/Library/Mail/V10/MailData/Signatures/x.plist", size: 1_000)
        let log = InMemoryOperationLog()
        let store = InMemoryMaintenanceRunStore()
        let (service, _) = makeService(fs: fs, log: log, store: store)

        let dry = await service.run(.speedUpMail, dryRun: true)
        #expect(dry.outcome == .dryRun)
        #expect(fs.trashed.isEmpty)

        let run = await service.run(.speedUpMail, dryRun: false)
        #expect(run.outcome == .succeeded)
        #expect(Set(fs.trashed) == [home + "/Library/Mail/V10/MailData/Envelope Index", home + "/Library/Mail/V10/MailData/Envelope Index-wal"])
        #expect(fs.deleted.isEmpty)
        #expect(fs.exists(URL(fileURLWithPath: home + "/Library/Mail/V10/MailData/Signatures/x.plist")))
        #expect(store.load()[.speedUpMail] != nil)
        #expect(((try? log.readAll()) ?? []).contains { $0.module == .maintenance && !$0.dryRun })
    }

    @Test func jsonRunStoreRoundTrips() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("maintenance.json")
        let store = JSONMaintenanceRunStore(fileURL: url)
        #expect(store.load().isEmpty)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        store.record(.flushDNS, at: date)
        store.record(.periodic, at: date)
        #expect(JSONMaintenanceRunStore(fileURL: url).load() == [.flushDNS: date, .periodic: date])
    }
}

@Suite("Maintenance advisor")
struct MaintenanceAdvisorTests {
    private func volume(freeGB: Int64, purgeableGB: Int64 = 0) -> VolumeUsage {
        VolumeUsage(name: "Macintosh HD", totalBytes: 500_000_000_000, availableBytes: freeGB * 1_000_000_000,
                    purgeableBytes: purgeableGB * 1_000_000_000)
    }

    @Test func recommendsOnlyWhenDiskIsTight() {
        #expect(MaintenanceAdvisor.recommendations(snapshotCount: 6, volume: volume(freeGB: 200)).isEmpty)
        #expect(MaintenanceAdvisor.recommendations(snapshotCount: 6, volume: volume(freeGB: 40)) == [.thinSnapshots])
        #expect(MaintenanceAdvisor.recommendations(snapshotCount: 0, volume: volume(freeGB: 40, purgeableGB: 20)) == [.freePurgeable])
        #expect(MaintenanceAdvisor.recommendations(snapshotCount: 0, volume: volume(freeGB: 40)).isEmpty)
        #expect(MaintenanceAdvisor.recommendations(snapshotCount: 6, volume: nil).isEmpty)
    }
}
