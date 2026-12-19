using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Startup;

namespace CleanAnalog.Core.Apps;

/// <summary>A running process as CleanAnalog sees it (read-only).</summary>
public sealed record RunningProcess
{
    public required int Pid { get; init; }
    /// <summary>"Obsidian.exe".</summary>
    public required string Name { get; init; }
    /// <summary>Full path of its program file; null when Windows would not say (another user, protected).</summary>
    public string? ImagePath { get; init; }
    public int SessionId { get; init; }
    /// <summary>Windows marks it critical: ending it stops the PC.</summary>
    public bool IsCritical { get; init; }
    /// <summary>It has a main window that can be asked to close.</summary>
    public bool HasWindow { get; init; }
    public string? WindowTitle { get; init; }
    /// <summary>Start time, so a reused process id is never mistaken for the same process.</summary>
    public DateTimeOffset? Started { get; init; }

    public bool SameProcess(RunningProcess other) =>
        other.Pid == Pid
        && string.Equals(other.ImagePath, ImagePath, StringComparison.OrdinalIgnoreCase)
        && (other.Started == null || Started == null || other.Started == Started);

    public string Display => WindowTitle is { Length: > 0 } t && !t.Equals(Name, StringComparison.OrdinalIgnoreCase) ? $"{Name} ({t})" : Name;
}

/// <summary>Lists, closes and ends processes. Fakes in tests and demo mode.</summary>
public interface IProcessControl
{
    IReadOnlyList<RunningProcess> List();
    RunningProcess? Find(int pid);
    int CurrentSessionId { get; }
    int CurrentProcessId { get; }
    /// <summary>Asks the process to close, like clicking its X. False when it has no window to ask.</summary>
    bool RequestClose(int pid);
    /// <summary>Ends the process. Returns an error, or null when it ended.</summary>
    string? Kill(int pid);
}

/// <summary>A process found in the program's folder that CleanAnalog leaves alone, and why.</summary>
public sealed record SkippedProcess(RunningProcess Process, string Reason);

public sealed record ProcessSelection(IReadOnlyList<RunningProcess> ToClose, IReadOnlyList<SkippedProcess> Skipped, IReadOnlyList<string> Services)
{
    public static readonly ProcessSelection None = new([], [], []);
    public bool IsEmpty => ToClose.Count == 0 && Skipped.Count == 0;
}

/// <summary>
/// Which running processes belong to a program: their program file is inside its own install
/// folder. Never Windows processes, critical processes, CleanAnalog itself, services (they stop
/// when their service is removed) or processes in another user's session.
/// </summary>
public static class ProgramProcesses
{
    static readonly HashSet<string> WindowsNames = new(StringComparer.OrdinalIgnoreCase)
    {
        "System", "Idle", "Registry", "Secure System", "Memory Compression", "smss.exe", "csrss.exe", "wininit.exe", "winlogon.exe", "services.exe",
        "lsass.exe", "lsaiso.exe", "svchost.exe", "fontdrvhost.exe", "dwm.exe", "explorer.exe", "sihost.exe", "taskhostw.exe", "ctfmon.exe",
        "conhost.exe", "RuntimeBroker.exe", "SearchHost.exe", "StartMenuExperienceHost.exe", "ShellExperienceHost.exe", "TextInputHost.exe",
        "audiodg.exe", "spoolsv.exe", "MsMpEng.exe", "SecurityHealthService.exe", "dllhost.exe", "WmiPrvSE.exe", "msiexec.exe",
        "TrustedInstaller.exe", "TiWorker.exe", "consent.exe", "LogonUI.exe", "userinit.exe", "smartscreen.exe", "SgrmBroker.exe",
    };

    public static ProcessSelection Select(IReadOnlyList<RunningProcess> all, string? folder, IReadOnlyList<ServiceInfo>? services, PathEnvironment env,
        int currentSession, int selfPid, Func<string, string>? expand = null)
    {
        if (folder == null || !AppFolder.IsSpecific(folder, env)) return ProcessSelection.None;
        var serviceNames = new List<string>();
        var serviceExes = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var s in services ?? [])
        {
            if (PathPointer.Program(s.PathName, expand) is not { } exe || !PathUtil.IsStrictlyInside(exe, folder)) continue;
            serviceNames.Add(s.Name);
            serviceExes.Add(exe);
        }
        var close = new List<RunningProcess>();
        var skipped = new List<SkippedProcess>();
        foreach (var p in all)
        {
            // Only processes whose program file is known to be in its folder; never a guess by name.
            if (p.ImagePath == null || !PathUtil.IsCleanAbsolute(p.ImagePath) || !PathUtil.IsStrictlyInside(p.ImagePath, folder)) continue;
            string? why = null;
            if (p.Pid == selfPid) why = "CleanAnalog itself";
            else if (p.Pid <= 4) why = "A Windows process";
            else if (p.IsCritical) why = "A critical system process";
            else if (WindowsNames.Contains(p.Name)) why = "A Windows process";
            else if (PathUtil.IsSameOrInside(p.ImagePath, env.Windows)) why = "Runs from the Windows folder";
            else if (p.SessionId == 0 || serviceExes.Contains(p.ImagePath)) why = "A service; it stops when its service is removed";
            else if (p.SessionId != currentSession) why = "Runs in another user's session";
            if (why != null) skipped.Add(new SkippedProcess(p, why));
            else close.Add(p);
        }
        return new ProcessSelection(close, skipped, serviceNames);
    }
}

public sealed record CloseReport(IReadOnlyList<RunningProcess> Closed, IReadOnlyList<RunningProcess> StillRunning, IReadOnlyList<(RunningProcess Process, string Error)> Errors, bool DryRun);

/// <summary>
/// Closes a program's processes: first politely (asks each window to close and waits), then,
/// only if the user agrees, ends what is left. Each process is checked again right before, so a
/// reused process id is never touched. Dry run only reports.
/// </summary>
public sealed class ProgramCloser(IProcessControl control)
{
    bool StillThere(RunningProcess p) => control.Find(p.Pid) is { } now && now.SameProcess(p);

    public async Task<CloseReport> CloseAsync(IReadOnlyList<RunningProcess> list, TimeSpan wait, bool dryRun, CancellationToken ct = default)
    {
        if (dryRun) return new CloseReport([], list, [], true);
        foreach (var p in list)
            if (StillThere(p)) control.RequestClose(p.Pid);
        var deadline = DateTime.UtcNow + wait;
        List<RunningProcess> left;
        while (true)
        {
            left = list.Where(StillThere).ToList();
            if (left.Count == 0 || DateTime.UtcNow >= deadline) break;
            await Task.Delay(250, ct);
        }
        return new CloseReport(list.Except(left).ToList(), left, [], false);
    }

    public CloseReport ForceEnd(IReadOnlyList<RunningProcess> list, bool dryRun)
    {
        if (dryRun) return new CloseReport([], list, [], true);
        var ended = new List<RunningProcess>();
        var errors = new List<(RunningProcess, string)>();
        foreach (var p in list)
        {
            if (!StillThere(p)) { ended.Add(p); continue; }
            if (control.Kill(p.Pid) is { } err) errors.Add((p, err));
            else ended.Add(p);
        }
        return new CloseReport(ended, errors.Select(e => e.Item1).ToList(), errors, false);
    }
}
