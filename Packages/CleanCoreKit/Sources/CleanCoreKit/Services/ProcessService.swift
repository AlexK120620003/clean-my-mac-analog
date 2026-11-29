import Foundation

/// Process list with CPU and memory per process, plus quitting. Implemented by WP5
/// (`MacProcessService`). CPU shares are measured between two consecutive `processes()` calls,
/// so the first call returns nil CPU values.
public protocol ProcessService: Sendable {
    func processes() -> [ProcessEntry]
    /// Graceful quit (apps get a normal Quit, other processes SIGTERM) or force quit (SIGKILL).
    /// Checks `ProcessTerminationPolicy` first and throws `TerminationError`.
    func terminate(_ process: ProcessEntry, force: Bool) throws
}
