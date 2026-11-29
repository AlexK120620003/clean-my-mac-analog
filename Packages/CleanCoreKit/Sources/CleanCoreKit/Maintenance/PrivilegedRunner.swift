import Foundation

/// Output of a command. stdout and stderr are merged, in order.
public struct CommandOutput: Sendable, Equatable {
    public let text: String

    public init(text: String) {
        self.text = text
    }
}

public enum PrivilegedRunnerError: Error, Equatable, LocalizedError {
    /// The user closed the password prompt.
    case cancelled
    /// A command exited with a non-zero status. `output` holds what it printed.
    case failed(status: Int, output: String)
    /// The runner itself could not start (osascript missing, sandbox, ...).
    case launchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .cancelled: "Cancelled at the password prompt."
        case let .failed(status, output): output.isEmpty ? "Failed with exit code \(status)." : "Failed with exit code \(status): \(output)"
        case let .launchFailed(text): "Could not start: \(text)"
        }
    }
}

/// Runs allowlisted commands as root. The single entry point for privileged work in the app.
///
/// Stage 1 (PLAN.md, section 5) is `OsascriptPrivilegedRunner`: the standard macOS password
/// prompt, once per call. Stage 2 can swap in an `SMAppService` helper behind the same protocol.
public protocol PrivilegedRunner: Sendable {
    /// Runs `commands` in order as root in one batch: one password prompt, stops at the first
    /// failure. `prompt` is the sentence shown in the password dialog, for example
    /// "CleanAnalog wants to flush the DNS cache."
    func run(_ commands: [PrivilegedCommand], prompt: String) async throws -> CommandOutput
}

// MARK: - Process launching

public struct ProcessResult: Sendable, Equatable {
    public let status: Int32
    /// stdout and stderr merged.
    public let output: String

    public init(status: Int32, output: String) {
        self.status = status
        self.output = output
    }
}

/// Launches a process without a shell. Abstracted so runners can be tested on Linux.
public protocol ProcessRunning: Sendable {
    func run(_ executable: String, _ arguments: [String]) async throws -> ProcessResult
}

/// `Foundation.Process` with stdout and stderr merged into one pipe, read to the end before
/// waiting for exit (so a chatty command can never fill the pipe and deadlock).
public struct FoundationProcessRunner: ProcessRunning {
    public init() {}

    public func run(_ executable: String, _ arguments: [String]) async throws -> ProcessResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe
                process.standardInput = FileHandle.nullDevice
                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: PrivilegedRunnerError.launchFailed(error.localizedDescription))
                    return
                }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(returning: ProcessResult(status: process.terminationStatus, output: String(decoding: data, as: UTF8.self)))
            }
        }
    }
}

// MARK: - osascript runner

/// `osascript -e 'do shell script "..." with administrator privileges'`.
///
/// Each call is a new osascript process, so macOS asks for the password every time
/// (the onboarding copy promises "once per task"). Commands are joined with `&&` and their
/// stderr is merged into stdout so the log panel shows everything.
public struct OsascriptPrivilegedRunner: PrivilegedRunner {
    public static let osascriptPath = "/usr/bin/osascript"
    public let processRunner: ProcessRunning

    public init(processRunner: ProcessRunning = FoundationProcessRunner()) {
        self.processRunner = processRunner
    }

    public func run(_ commands: [PrivilegedCommand], prompt: String) async throws -> CommandOutput {
        guard !commands.isEmpty else { return CommandOutput(text: "") }
        let script = Self.appleScript(for: commands, prompt: prompt)
        let result = try await processRunner.run(Self.osascriptPath, ["-e", script])
        guard result.status == 0 else { throw Self.parseError(result.output) }
        return CommandOutput(text: Self.trimTrailingNewlines(result.output))
    }

    /// The shell line run as root.
    public static func shellScript(for commands: [PrivilegedCommand]) -> String {
        commands.map { $0.shellLine + " 2>&1" }.joined(separator: " && ")
    }

    public static func appleScript(for commands: [PrivilegedCommand], prompt: String) -> String {
        "do shell script \(AppleScriptQuoting.string(shellScript(for: commands)))"
            + " with prompt \(AppleScriptQuoting.string(prompt))"
            + " with administrator privileges without altering line endings"
    }

    /// osascript reports failures on stderr as
    /// `0:182: execution error: <message> (<code>)`. Code -128 is "User canceled";
    /// any other code is the shell's exit status and the message is the command output.
    public static func parseError(_ output: String) -> PrivilegedRunnerError {
        let text = trimTrailingNewlines(output)
        guard let marker = text.range(of: "execution error: ") else {
            return .failed(status: 1, output: text)
        }
        var message = String(text[marker.upperBound...])
        var code = 1
        if message.hasSuffix(")"), let open = message.range(of: " (", options: .backwards) {
            let inside = message[open.upperBound..<message.index(before: message.endIndex)]
            if let parsed = Int(inside) {
                code = parsed
                message = String(message[..<open.lowerBound])
            }
        }
        if code == -128 { return .cancelled }
        // do shell script turns line endings into \r unless told otherwise; errors keep them.
        message = message.replacingOccurrences(of: "\r", with: "\n")
        return .failed(status: code, output: message)
    }

    static func trimTrailingNewlines(_ text: String) -> String {
        var t = Substring(text)
        while let last = t.last, last == "\n" || last == "\r" { t.removeLast() }
        return String(t)
    }
}

// MARK: - Simulated runner (demo mode, tests)

/// Never executes anything. Records the commands and answers with canned output.
public final class SimulatedPrivilegedRunner: PrivilegedRunner, @unchecked Sendable {
    public enum Behaviour: Sendable {
        case succeed
        case cancel
        case fail(status: Int, output: String)
    }

    private let lock = NSLock()
    private var _calls: [(commands: [PrivilegedCommand], prompt: String)] = []
    public var behaviour: Behaviour
    public let delay: Duration

    public init(behaviour: Behaviour = .succeed, delay: Duration = .zero) {
        self.behaviour = behaviour
        self.delay = delay
    }

    public var calls: [(commands: [PrivilegedCommand], prompt: String)] {
        lock.lock(); defer { lock.unlock() }
        return _calls
    }

    public func run(_ commands: [PrivilegedCommand], prompt: String) async throws -> CommandOutput {
        // NSLock.lock() is unavailable in async functions; withLock is the scoped form.
        let behaviour = lock.withLock {
            _calls.append((commands, prompt))
            return self.behaviour
        }
        if delay > .zero { try? await Task.sleep(for: delay) }
        switch behaviour {
        case .succeed:
            return CommandOutput(text: commands.map { "[demo] \($0) (not executed)" }.joined(separator: "\n"))
        case .cancel:
            throw PrivilegedRunnerError.cancelled
        case let .fail(status, output):
            throw PrivilegedRunnerError.failed(status: status, output: output)
        }
    }
}
