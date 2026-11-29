import Foundation

/// Runs a fixed system tool and collects its output. Used by WP4 for `launchctl`, `sfltool`
/// and `osascript`. Arguments are passed as an array, never through a shell.
struct CommandResult: Sendable {
    let status: Int32
    let stdout: String
    let stderr: String
    let timedOut: Bool

    var succeeded: Bool { status == 0 && !timedOut }
    /// stderr if it says anything, else stdout. For error messages.
    var message: String {
        let err = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return err.isEmpty ? stdout.trimmingCharacters(in: .whitespacesAndNewlines) : err
    }
}

enum CommandRunner {
    /// Blocking. Call from a background task. Both pipes are drained concurrently so a large
    /// output (sfltool dumps run to hundreds of KB) cannot fill the pipe buffer and deadlock.
    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 30) -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice

        let output = OutputBox()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            output.setOut(outPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            output.setErr(errPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }

        do {
            try process.run()
        } catch {
            // Close our write ends so the readers finish.
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForWriting.close()
            group.wait()
            return CommandResult(status: -1, stdout: "", stderr: "Could not start \(executable): \(error.localizedDescription)", timedOut: false)
        }

        var timedOut = false
        if group.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            _ = group.wait(timeout: .now() + 2)
        }
        process.waitUntilExit()
        let (out, err) = output.values
        return CommandResult(
            status: process.terminationStatus,
            stdout: String(decoding: out, as: UTF8.self),
            stderr: String(decoding: err, as: UTF8.self),
            timedOut: timedOut
        )
    }

    /// Runs a fixed shell command through the standard macOS administrator password prompt
    /// (`do shell script ... with administrator privileges`). Callers build `command` only from
    /// validated labels and paths. WP6 will replace this with its shared `PrivilegedRunner`.
    static func runAsAdmin(_ command: String, prompt: String, timeout: TimeInterval = 300) -> CommandResult {
        let script = "do shell script \"\(appleScriptEscaped(command))\" with prompt \"\(appleScriptEscaped(prompt))\" with administrator privileges without altering line endings"
        return run("/usr/bin/osascript", ["-e", script], timeout: timeout)
    }

    /// `osascript` exits with -128 ("User canceled") when the password prompt is dismissed.
    static func isUserCancel(_ result: CommandResult) -> Bool {
        result.stderr.contains("-128") || result.stderr.localizedCaseInsensitiveContains("user canceled")
    }

    static func appleScriptEscaped(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}

private final class OutputBox: @unchecked Sendable {
    private let lock = NSLock()
    private var out = Data()
    private var err = Data()

    func setOut(_ data: Data) { lock.lock(); out = data; lock.unlock() }
    func setErr(_ data: Data) { lock.lock(); err = data; lock.unlock() }
    var values: (Data, Data) { lock.lock(); defer { lock.unlock() }; return (out, err) }
}
