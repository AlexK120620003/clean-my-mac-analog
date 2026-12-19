using System.Text.RegularExpressions;
using CleanAnalog.Core.Journal;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Services;

namespace CleanAnalog.Core.Maintenance;

/// <summary>Stable task ids (stored as last-run keys, keep them stable).</summary>
public enum MaintenanceTaskId
{
    RestorePoints, ComponentCleanup, FlushDns, RebuildSearchIndex, CheckSystemFiles, RepairImage,
    CheckDisk, OptimizeDrive, ResetNetwork, ClearUpdateCache, ResetProfilePermissions, RestartExplorer, RebuildIconCache,
}

/// <summary>Static description of one task (spec 18). Live state (last run, recommended) lives in the screen.</summary>
public sealed record MaintenanceTask(
    MaintenanceTaskId Id,
    string Title,
    string Summary,
    string WhenToUse,
    string? Note,
    bool RequiresAdmin,
    bool RemovesData,
    string Glyph)
{
    public string Key => Id.ToString();
}

/// <summary>One command a task runs.</summary>
public abstract record MaintenanceStep
{
    /// <summary>English: it is journaled.</summary>
    public abstract string Display { get; }
    /// <summary>What the screen shows, in the UI language.</summary>
    public virtual string DisplayUi => Display;
}

/// <summary>Runs elevated through UAC, only from the fixed <see cref="PrivilegedCommand"/> list.</summary>
public sealed record ElevatedStep(PrivilegedCommand Command) : MaintenanceStep
{
    public override string Display => Command.Display + "   (as administrator)";
    public override string DisplayUi => Command.Display + "   " + L.T("(as administrator)");
}

/// <summary>Runs with normal rights. <see cref="Detached"/>: start and do not wait (Explorer).</summary>
public sealed record PlainStep(string FileName, IReadOnlyList<string> Args, bool Detached = false) : MaintenanceStep
{
    public override string Display => Path.GetFileName(FileName) + (Args.Count > 0 ? " " + string.Join(' ', Args) : "");
}

/// <summary>Machine facts the commands need.</summary>
public sealed record MaintenanceContext(char SystemDrive, string UserProfile, string SystemDir, string WindowsDir);

public static class MaintenanceCatalog
{
    public static readonly IReadOnlyList<MaintenanceTask> All =
    [
        new(MaintenanceTaskId.RestorePoints, "Delete the oldest restore point",
            "Deletes the oldest shadow copy (restore point) on the system drive. Newer ones stay.",
            "The disk is almost full and System Protection keeps several restore points.",
            "Each restore point is a way back after a bad update. CleanAnalog only deletes the oldest one.", true, true, "\uE81C"),
        new(MaintenanceTaskId.ComponentCleanup, "Clean up Windows components",
            "Removes superseded versions of Windows components from the component store (WinSxS).",
            "After big updates, when the disk is tight. Often frees several gigabytes.",
            "Takes several minutes. Updates installed before this can no longer be uninstalled.", true, true, "\uE74C"),
        new(MaintenanceTaskId.FlushDns, "Flush DNS cache",
            "Clears cached DNS lookups so Windows asks the DNS server again.",
            "A site does not open after a DNS or VPN change.", null, false, false, "\uE968"),
        new(MaintenanceTaskId.RebuildSearchIndex, "Rebuild the search index",
            "Stops Windows Search, deletes its index and starts it again, so the index is built from scratch.",
            "Search misses files you know exist.",
            "Indexing takes a while and uses CPU in the background.", true, false, "\uE721"),
        new(MaintenanceTaskId.CheckSystemFiles, "Check system files",
            "Runs System File Checker (sfc /scannow), which repairs damaged Windows files.",
            "Windows behaves oddly: settings crash, features stop working.",
            "Takes 10 to 30 minutes.", true, false, "\uE9F5"),
        new(MaintenanceTaskId.RepairImage, "Repair the Windows image",
            "Runs DISM /RestoreHealth, which repairs the component store that System File Checker uses.",
            "System File Checker reports files it could not repair.",
            "Needs an internet connection and can take a long time.", true, false, "\uE90F"),
        new(MaintenanceTaskId.CheckDisk, "Check the disk",
            "Scans the system drive for file system errors while you keep working (chkdsk /scan).",
            "Files vanish or Windows reports disk errors.", null, true, false, "\uEDA2"),
        new(MaintenanceTaskId.OptimizeDrive, "Optimize the drive",
            "Trims an SSD or defragments a hard disk.",
            "Rarely needed by hand.",
            "Windows already does this on a weekly schedule.", true, false, "\uE9E9"),
        new(MaintenanceTaskId.ResetNetwork, "Reset network settings",
            "Resets Winsock and the TCP/IP stack to their defaults.",
            "No network although Wi-Fi or the cable is connected, after other fixes failed.",
            "Needs a restart. VPN and proxy software may have to be set up again.", true, false, "\uE839"),
        new(MaintenanceTaskId.ClearUpdateCache, "Clear the Windows Update cache",
            "Stops Windows Update, deletes downloaded update files and starts it again.",
            "Updates fail to install or stay stuck downloading.",
            "Pending updates download again.", true, true, "\uE895"),
        new(MaintenanceTaskId.ResetProfilePermissions, "Reset your user folder permissions",
            "Resets the permissions of every file in your user folder to the inherited defaults (icacls /reset).",
            "Files in your user folder say access denied.",
            "Can take a long time and cannot be undone. Custom sharing permissions are lost.", true, false, "\uE8D7"),
        new(MaintenanceTaskId.RestartExplorer, "Restart Explorer",
            "Closes and starts Windows Explorer again: the taskbar, Start and the desktop.",
            "The taskbar or Start menu stops responding.",
            "Open File Explorer windows close.", false, false, "\uE7EF"),
        new(MaintenanceTaskId.RebuildIconCache, "Rebuild the icon cache",
            "Tells Windows to refresh its icon cache (ie4uinit -show).",
            "Programs show blank or wrong icons.", null, false, false, "\uE8B9"),
    ];

    public static MaintenanceTask Get(MaintenanceTaskId id) => All.First(t => t.Id == id);

    /// <summary>The commands a task runs, in order. Admin steps come only from <see cref="PrivilegedCommand"/>.</summary>
    public static IReadOnlyList<MaintenanceStep> Steps(MaintenanceTaskId id, MaintenanceContext c)
    {
        string Sys(string exe) => Path.Combine(c.SystemDir, exe);
        return id switch
        {
            MaintenanceTaskId.RestorePoints => [new ElevatedStep(PrivilegedCommand.DeleteOldestShadowCopy(c.SystemDrive))],
            MaintenanceTaskId.ComponentCleanup => [new ElevatedStep(PrivilegedCommand.ComponentCleanup())],
            MaintenanceTaskId.FlushDns => [new PlainStep(Sys("ipconfig.exe"), ["/flushdns"])],
            MaintenanceTaskId.RebuildSearchIndex => [new ElevatedStep(PrivilegedCommand.RebuildSearchIndex())],
            MaintenanceTaskId.CheckSystemFiles => [new ElevatedStep(PrivilegedCommand.SfcScan())],
            MaintenanceTaskId.RepairImage => [new ElevatedStep(PrivilegedCommand.DismRestoreHealth())],
            MaintenanceTaskId.CheckDisk => [new ElevatedStep(PrivilegedCommand.ChkdskScan(c.SystemDrive))],
            MaintenanceTaskId.OptimizeDrive => [new ElevatedStep(PrivilegedCommand.Optimize(c.SystemDrive))],
            MaintenanceTaskId.ResetNetwork => [new ElevatedStep(PrivilegedCommand.WinsockReset()), new ElevatedStep(PrivilegedCommand.IpReset())],
            MaintenanceTaskId.ClearUpdateCache => [new ElevatedStep(PrivilegedCommand.ClearWindowsUpdateCache())],
            MaintenanceTaskId.ResetProfilePermissions => [new ElevatedStep(PrivilegedCommand.ResetProfilePermissions(c.UserProfile))],
            MaintenanceTaskId.RestartExplorer =>
            [
                new PlainStep(Sys("taskkill.exe"), ["/f", "/im", "explorer.exe"]),
                new PlainStep(Path.Combine(c.WindowsDir, "explorer.exe"), [], Detached: true),
            ],
            MaintenanceTaskId.RebuildIconCache => [new PlainStep(Sys("ie4uinit.exe"), ["-show"])],
            _ => [],
        };
    }
}

/// <summary>Which tasks to highlight. Deliberately conservative: only when the disk is actually tight.</summary>
public static class MaintenanceAdvisor
{
    public const double TightFreeFraction = 0.15;

    public static IReadOnlySet<MaintenanceTaskId> Recommend(long? freeBytes, long? totalBytes, int? restorePoints)
    {
        var set = new HashSet<MaintenanceTaskId>();
        if (freeBytes is not { } free || totalBytes is not { } total || total <= 0) return set;
        if ((double)free / total >= TightFreeFraction) return set;
        if (restorePoints is > 1) set.Add(MaintenanceTaskId.RestorePoints);
        set.Add(MaintenanceTaskId.ComponentCleanup);
        return set;
    }

    /// <summary>Card text for Smart Scan.</summary>
    public static string Summary(IReadOnlySet<MaintenanceTaskId> recommended, int? restorePoints)
    {
        if (recommended.Count == 0) return L.T("No task is recommended right now.");
        if (recommended.Contains(MaintenanceTaskId.RestorePoints))
            return L.F("Disk space is tight. {0} restore points are kept; the oldest can go.", restorePoints);
        return L.T("Disk space is tight. Cleaning up Windows components often frees gigabytes.");
    }
}

/// <summary>Parses "vssadmin list shadows". Unknown output gives null, never a made-up count.</summary>
public static partial class ShadowCopyParser
{
    [GeneratedRegex(@"^\s+[^{}:]+:\s*\{[0-9a-fA-F-]{36}\}\s*$")]
    private static partial Regex ShadowIdLine();

    [GeneratedRegex(@"\(([A-Za-z]):\)")]
    private static partial Regex DriveInLine();

    /// <summary>Number of shadow copies of <paramref name="drive"/>, or null when the output is not understood.</summary>
    public static int? Count(string output, char drive)
    {
        if (string.IsNullOrWhiteSpace(output)) return null;
        var lines = output.Replace("\r", "").Split('\n');
        int count = 0;
        bool sawAnyBlock = false;
        // Each block: indented "Shadow Copy ID: {guid}" then "Original Volume: (C:)\\?\Volume{...}\".
        for (int i = 0; i < lines.Length; i++)
        {
            if (!ShadowIdLine().IsMatch(lines[i])) continue;
            sawAnyBlock = true;
            for (int j = i + 1; j < Math.Min(lines.Length, i + 4); j++)
            {
                var m = DriveInLine().Match(lines[j]);
                if (!m.Success) continue;
                if (char.ToUpperInvariant(m.Groups[1].Value[0]) == char.ToUpperInvariant(drive)) count++;
                break;
            }
        }
        if (sawAnyBlock) return count;
        // "No items found that satisfy the query." (English) is the only empty answer we trust.
        return output.Contains("No items found", StringComparison.OrdinalIgnoreCase) ? 0 : null;
    }
}

public enum MaintenanceOutcomeKind { Done, DryRun, Cancelled, Failed }

public sealed record MaintenanceOutcome(MaintenanceOutcomeKind Kind, IReadOnlyList<string> Commands, string Message, string Output = "");

/// <summary>Runs steps for real. Platform supplies the detached start (Explorer).</summary>
public interface IMaintenanceRunner
{
    Task<CommandResult> RunAsync(MaintenanceStep step, CancellationToken ct = default);
}

public sealed class MaintenanceRunner(ICommandRunner plain, IElevatedRunner elevated, Func<string, IReadOnlyList<string>, bool> startDetached) : IMaintenanceRunner
{
    public async Task<CommandResult> RunAsync(MaintenanceStep step, CancellationToken ct = default) => step switch
    {
        ElevatedStep e => await elevated.RunAsync(e.Command, ct),
        PlainStep { Detached: true } d => startDetached(d.FileName, d.Args) ? new CommandResult(0, "", "") : new CommandResult(-1, "", "Could not start " + Path.GetFileName(d.FileName)),
        PlainStep p => await plain.RunAsync(p.FileName, p.Args, TimeSpan.FromMinutes(5), ct),
        _ => new CommandResult(-1, "", "Unknown step"),
    };
}

/// <summary>Runs one task: dry run only reports the commands; every run is journaled.</summary>
public sealed class MaintenanceExecutor(IMaintenanceRunner runner, OperationJournal journal)
{
    public const int UacCancelled = 1223;

    public async Task<MaintenanceOutcome> RunAsync(MaintenanceTask task, IReadOnlyList<MaintenanceStep> steps, bool dryRun, CancellationToken ct = default)
    {
        var commands = steps.Select(s => s.Display).ToList();
        if (dryRun)
        {
            Journal(task, true, 0, 0, commands, []);
            return new MaintenanceOutcome(MaintenanceOutcomeKind.DryRun, commands, L.T("Dry run, nothing executed."));
        }

        var output = new System.Text.StringBuilder();
        foreach (var step in steps)
        {
            var r = await runner.RunAsync(step, ct);
            if (!string.IsNullOrWhiteSpace(r.StdOut)) output.AppendLine(r.StdOut.Trim());
            if (r.ExitCode == UacCancelled && step is ElevatedStep)
            {
                Journal(task, false, 0, 1, commands, [new OperationError(step.Display, "Cancelled")]);
                return new MaintenanceOutcome(MaintenanceOutcomeKind.Cancelled, commands, L.T("Cancelled."), output.ToString());
            }
            // taskkill reports 128 when Explorer was not running; that is fine for a restart.
            var tolerated = step is PlainStep p && Path.GetFileName(p.FileName).Equals("taskkill.exe", StringComparison.OrdinalIgnoreCase);
            if (!r.Ok && !tolerated)
            {
                // The journal keeps English; the message is in the UI language.
                var why = r.TimedOut ? "Timed out." : !string.IsNullOrWhiteSpace(r.StdErr) ? r.StdErr.Trim() : $"Exit code {r.ExitCode}.";
                var whyUi = r.TimedOut ? L.T("Timed out.") : !string.IsNullOrWhiteSpace(r.StdErr) ? r.StdErr.Trim() : L.F("Exit code {0}.", r.ExitCode);
                Journal(task, false, 0, 1, commands, [new OperationError(step.Display, why)]);
                return new MaintenanceOutcome(MaintenanceOutcomeKind.Failed, commands, L.F("Failed: {0}", whyUi), output.ToString());
            }
        }
        Journal(task, false, 1, 0, commands, []);
        return new MaintenanceOutcome(MaintenanceOutcomeKind.Done, commands, L.T("Done."), output.ToString());
    }

    void Journal(MaintenanceTask task, bool dry, int ok, int failed, List<string> commands, List<OperationError> errors) =>
        journal.Append(new OperationRecord
        {
            Module = "maintenance", Mode = "action", DryRun = dry, Succeeded = ok, Failed = failed,
            Title = task.Title, Paths = commands, Errors = errors,
        });
}
