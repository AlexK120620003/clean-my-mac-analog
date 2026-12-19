namespace CleanAnalog.Core.Apps;

/// <summary>
/// Starts a program's own uninstaller and waits for it. The Windows implementation uses the
/// shell, so the uninstaller can ask for administrator rights itself. Returns the exit code, or
/// null when it could not start (the message says why).
/// </summary>
public interface IUninstallLauncher
{
    Task<(int? ExitCode, string? Error)> RunAsync(CommandParts command, CancellationToken ct = default);
}
