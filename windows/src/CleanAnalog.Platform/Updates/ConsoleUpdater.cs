using System.Diagnostics;
using CleanAnalog.Core.Apps;

namespace CleanAnalog.Platform.Updates;

/// <summary>Runs one update the user asked for, in a visible console window so they see the tool and answer its prompts.</summary>
public interface IPackageUpdater
{
    Task<(int? ExitCode, string? Error)> RunAsync(CommandParts command, CancellationToken ct = default);
}

public sealed class ConsoleUpdater : IPackageUpdater
{
    public async Task<(int? ExitCode, string? Error)> RunAsync(CommandParts command, CancellationToken ct = default)
    {
        try
        {
            // cmd /c keeps the window open on errors ("pause" only when the tool failed).
            var cmd = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "cmd.exe");
            var line = $"/d /c \"{command.FileName} {command.Arguments} || pause\"";
            using var p = Process.Start(new ProcessStartInfo(cmd, line) { UseShellExecute = true });
            if (p == null) return (null, "Could not start " + command.FileName);
            await p.WaitForExitAsync(ct);
            return (p.ExitCode, null);
        }
        catch (Exception ex) { return (null, ex.Message); }
    }
}
