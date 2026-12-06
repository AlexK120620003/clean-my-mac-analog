import AppKit
import CleanCoreKit
import CoreServices
import Foundation
import Security

// WP3: macOS implementations of the app services (CleanCoreKit/Services/AppServices.swift).

/// Info.plist, code signature team ID, Spotlight last-used date and write permissions.
public struct MacAppMetadataReader: AppMetadataReader {
    public init() {}

    public func metadata(forAppAt url: URL) -> AppBundleMetadata? {
        let plistURL = url.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let bundleID = info["CFBundleIdentifier"] as? String, !bundleID.isEmpty else {
            return nil
        }
        // Finder's name ("Visual Studio Code"), then the plist names as alternates ("Code").
        var displayName = FileManager.default.displayName(atPath: url.path)
        if displayName.lowercased().hasSuffix(".app") { displayName = String(displayName.dropLast(4)) }
        let plistNames = [info["CFBundleDisplayName"], info["CFBundleName"]].compactMap { $0 as? String }.filter { !$0.isEmpty }
        let version = (info["CFBundleShortVersionString"] as? String) ?? (info["CFBundleVersion"] as? String)

        return AppBundleMetadata(
            bundleID: bundleID,
            name: displayName,
            alternateNames: plistNames.filter { $0 != displayName },
            version: version,
            executableName: info["CFBundleExecutable"] as? String,
            teamID: Self.teamID(of: url),
            lastUsed: Self.lastUsed(of: url),
            isDeletable: Self.isDeletable(url),
            isProtected: Self.isOnReadOnlyVolume(url)
        )
    }

    /// Reads the signature without validating it (fast, no network).
    static func teamID(of url: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }

    static func lastUsed(of url: URL) -> Date? {
        guard let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    /// Moving a directory needs write access to its parent and to the directory itself
    /// (its ".." entry changes). Root-owned bundles from .pkg installers fail this.
    static func isDeletable(_ url: URL) -> Bool {
        let fm = FileManager.default
        return fm.isWritableFile(atPath: url.deletingLastPathComponent().path) && fm.isWritableFile(atPath: url.path)
    }

    /// Apps on the sealed system volume (Safari, through the /Applications firmlink).
    static func isOnReadOnlyVolume(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly ?? false
    }
}

/// Runs `brew` without a shell. stdin is /dev/null, so a cask that needs sudo fails fast
/// ("a terminal is required") instead of hanging; the UI then offers the command for Terminal.
public struct MacHomebrewService: HomebrewService {
    public static let candidatePaths = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
    public let brewPath: String?

    public init(brewPath: String? = MacHomebrewService.candidatePaths.first { FileManager.default.isExecutableFile(atPath: $0) }) {
        self.brewPath = brewPath
    }

    public var isAvailable: Bool { brewPath != nil }

    public func installedCasks() async -> [HomebrewCask] {
        guard let brewPath else { return [] }
        let result = await ProcessRunner.run(brewPath, ["info", "--cask", "--json=v2", "--installed"], timeout: 60, separateErrors: true)
        guard result.succeeded else { return [] }
        return (try? HomebrewCaskParser.parse(Data(result.output.utf8))) ?? []
    }

    public func uninstall(cask token: String, zap: Bool) async -> CommandResult {
        guard let brewPath else { return CommandResult(exitCode: 127, output: "Homebrew is not installed.") }
        guard HomebrewCaskParser.isValidToken(token) else { return CommandResult(exitCode: 2, output: "Invalid cask name: \(token)") }
        return await ProcessRunner.run(brewPath, HomebrewCommand.uninstallArguments(cask: token, zap: zap), timeout: 600)
    }
}

/// Quits apps through NSRunningApplication and unloads user launch agents with launchctl.
public struct MacAppProcessControl: AppProcessControlling {
    public init() {}

    public func isRunning(bundleID: String) async -> Bool {
        await MainActor.run { !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty }
    }

    public func quit(bundleID: String, timeout: Duration) async -> Bool {
        await MainActor.run {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) { app.terminate() }
        }
        return await waitUntilGone(bundleID, timeout: timeout)
    }

    public func forceQuit(bundleID: String) async -> Bool {
        await MainActor.run {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) { app.forceTerminate() }
        }
        return await waitUntilGone(bundleID, timeout: .seconds(5))
    }

    public func unloadLaunchAgent(at plist: URL) async {
        _ = await ProcessRunner.run("/bin/launchctl", ["bootout", "gui/\(getuid())", plist.path], timeout: 15)
    }

    private func waitUntilGone(_ bundleID: String, timeout: Duration) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if !(await isRunning(bundleID: bundleID)) { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return !(await isRunning(bundleID: bundleID))
    }
}

/// Minimal Process wrapper: no shell, combined stdout and stderr, timeout.
enum ProcessRunner {
    /// `separateErrors`: keep stderr out of the output. Needed when the output is parsed (JSON):
    /// brew writes progress such as "==> Downloading .../cask.jws.json" to stderr whenever its
    /// own cache is stale, and one such line in front of the JSON made the whole answer unreadable.
    /// stderr is then only added to the output of a command that failed, as its error message.
    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval, separateErrors: Bool = false) async -> CommandResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: runSync(executable, arguments, timeout: timeout, separateErrors: separateErrors))
            }
        }
    }

    static func runSync(_ executable: String, _ arguments: [String], timeout: TimeInterval, separateErrors: Bool = false) -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        env["HOMEBREW_NO_ANALYTICS"] = "1"
        env["HOMEBREW_NO_ENV_HINTS"] = "1"
        env["HOMEBREW_NO_COLOR"] = "1"
        // GUI apps get a minimal PATH; brew needs its own bin folder and the system tools.
        let dir = (executable as NSString).deletingLastPathComponent
        env["PATH"] = [dir, "/usr/bin", "/bin", "/usr/sbin", "/sbin", env["PATH"] ?? ""].joined(separator: ":")
        process.environment = env
        let pipe = Pipe()
        let errorPipe = separateErrors ? Pipe() : pipe
        process.standardOutput = pipe
        process.standardError = errorPipe
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return CommandResult(exitCode: 127, output: "Could not start \(executable): \(error.localizedDescription)")
        }
        let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        // Both pipes are read until EOF while the process runs, so a large output cannot fill one and block it.
        let errors = ErrorOutput()
        let errorsRead = DispatchGroup()
        if separateErrors {
            errorsRead.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                errors.set(errorPipe.fileHandleForReading.readDataToEndOfFile())
                errorsRead.leave()
            }
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        errorsRead.wait()
        timer.cancel()
        var output = String(decoding: data, as: UTF8.self)
        if separateErrors, process.terminationStatus != 0 {
            output += String(decoding: errors.value, as: UTF8.self)
        }
        return CommandResult(exitCode: process.terminationStatus, output: output)
    }
}

private final class ErrorOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func set(_ value: Data) { lock.lock(); data = value; lock.unlock() }
    var value: Data { lock.lock(); defer { lock.unlock() }; return data }
}
