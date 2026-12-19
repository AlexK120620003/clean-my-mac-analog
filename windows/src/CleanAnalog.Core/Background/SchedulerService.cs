using CleanAnalog.Core.Services;

namespace CleanAnalog.Core.Background;

/// <summary>The HKCU Run key (launch at sign-in). Implemented with the registry in Platform, faked in tests and demo mode.</summary>
public interface IRunEntryStore
{
    string? Read(string name);
    void Write(string name, string value);
    void Remove(string name);
}

/// <summary>What is registered right now.</summary>
public sealed record BackgroundStatus(bool ScheduledTaskExists, bool LaunchAtLoginRegistered, string? RunEntryValue);

/// <summary>What <see cref="ISchedulerService.ApplyAsync"/> did. Empty <see cref="Actions"/> = nothing needed changing.</summary>
public sealed record BackgroundApplyResult(IReadOnlyList<string> Actions, IReadOnlyList<string> Errors)
{
    public bool Ok => Errors.Count == 0;
}

/// <summary>
/// Registers the scheduled-cleanup task and the launch-at-sign-in entry from settings (spec 28).
/// Nothing is registered until the user turns the setting on; turning it off removes it again.
/// </summary>
public interface ISchedulerService
{
    /// <summary>Read-only check of what is registered.</summary>
    Task<BackgroundStatus> StatusAsync(CancellationToken ct = default);

    /// <summary>Makes the system match the two settings. Only changes what differs.</summary>
    Task<BackgroundApplyResult> ApplyAsync(bool scheduleEnabled, bool launchAtLogin, CancellationToken ct = default);
}

/// <summary>Command lines for the Task Scheduler task and the Run entry. Pure, so they are unit tested.</summary>
public static class BackgroundCommands
{
    /// <summary>Task name in the Task Scheduler root (a new folder can need admin rights, the root does not).</summary>
    public const string TaskName = "CleanAnalog Scheduled Cleanup";
    /// <summary>Value name under HKCU\Software\Microsoft\Windows\CurrentVersion\Run.</summary>
    public const string RunValueName = "CleanAnalog";
    public const string RunKeyPath = @"Software\Microsoft\Windows\CurrentVersion\Run";

    public static string SchtasksPath(string? systemDir = null) =>
        Path.Combine(systemDir ?? Environment.GetFolderPath(Environment.SpecialFolder.System), "schtasks.exe");

    /// <summary>The app path must be a plain absolute .exe path: it ends up in a command line.</summary>
    public static string CheckExe(string exePath)
    {
        if (string.IsNullOrWhiteSpace(exePath) || !Path.IsPathFullyQualified(exePath) || exePath.Contains('"')
            || !exePath.EndsWith(".exe", StringComparison.OrdinalIgnoreCase) || exePath.Any(char.IsControl))
            throw new ArgumentException("Bad program path", nameof(exePath));
        return exePath;
    }

    /// <summary>Hourly task, current user, normal rights; the app decides itself whether a cleanup is due.</summary>
    public static IReadOnlyList<string> CreateTaskArgs(string exePath) =>
        ["/Create", "/TN", TaskName, "/TR", $"\"{CheckExe(exePath)}\" --scheduled-cleanup", "/SC", "HOURLY", "/MO", "1", "/RL", "LIMITED", "/F"];

    public static IReadOnlyList<string> DeleteTaskArgs() => ["/Delete", "/TN", TaskName, "/F"];

    public static IReadOnlyList<string> QueryTaskArgs() => ["/Query", "/TN", TaskName];

    /// <summary>Run entry: starts in the tray without opening a window.</summary>
    public static string RunEntryValue(string exePath) => $"\"{CheckExe(exePath)}\" --background";
}

/// <summary>Real implementation over <see cref="ICommandRunner"/> (schtasks.exe) and <see cref="IRunEntryStore"/>.</summary>
public sealed class SchedulerService : ISchedulerService
{
    readonly ICommandRunner _runner;
    readonly IRunEntryStore _run;
    readonly string _exe;
    readonly string _schtasks;

    public SchedulerService(ICommandRunner runner, IRunEntryStore runEntries, string exePath, string? schtasksPath = null)
    {
        _runner = runner; _run = runEntries; _exe = BackgroundCommands.CheckExe(exePath);
        _schtasks = schtasksPath ?? BackgroundCommands.SchtasksPath();
    }

    public async Task<BackgroundStatus> StatusAsync(CancellationToken ct = default)
    {
        var q = await _runner.RunAsync(_schtasks, BackgroundCommands.QueryTaskArgs(), TimeSpan.FromSeconds(20), ct);
        string? value = null;
        try { value = _run.Read(BackgroundCommands.RunValueName); } catch { }
        return new BackgroundStatus(q.Ok, value != null, value);
    }

    public async Task<BackgroundApplyResult> ApplyAsync(bool scheduleEnabled, bool launchAtLogin, CancellationToken ct = default)
    {
        var actions = new List<string>();
        var errors = new List<string>();
        var status = await StatusAsync(ct);

        if (scheduleEnabled && !status.ScheduledTaskExists)
        {
            var r = await _runner.RunAsync(_schtasks, BackgroundCommands.CreateTaskArgs(_exe), TimeSpan.FromSeconds(30), ct);
            if (r.Ok) actions.Add("Created the scheduled cleanup task"); else errors.Add(Localization.L.T("Could not create the scheduled task.") + " " + FirstLine(r));
        }
        else if (!scheduleEnabled && status.ScheduledTaskExists)
        {
            var r = await _runner.RunAsync(_schtasks, BackgroundCommands.DeleteTaskArgs(), TimeSpan.FromSeconds(30), ct);
            if (r.Ok) actions.Add("Removed the scheduled cleanup task"); else errors.Add(Localization.L.T("Could not remove the scheduled task.") + " " + FirstLine(r));
        }

        var wanted = BackgroundCommands.RunEntryValue(_exe);
        try
        {
            if (launchAtLogin && !string.Equals(status.RunEntryValue, wanted, StringComparison.OrdinalIgnoreCase))
            {
                _run.Write(BackgroundCommands.RunValueName, wanted);
                actions.Add("Added CleanAnalog to sign-in");
            }
            else if (!launchAtLogin && status.LaunchAtLoginRegistered)
            {
                _run.Remove(BackgroundCommands.RunValueName);
                actions.Add("Removed CleanAnalog from sign-in");
            }
        }
        catch (Exception ex) { errors.Add(Localization.L.T("Could not change launch at sign-in.") + " " + ex.Message); }

        return new BackgroundApplyResult(actions, errors);
    }

    static string FirstLine(CommandResult r)
    {
        var text = (string.IsNullOrWhiteSpace(r.StdErr) ? r.StdOut : r.StdErr).Trim();
        var line = text.Split('\n').FirstOrDefault()?.Trim();
        return string.IsNullOrEmpty(line) ? Localization.L.F("Exit code {0}.", r.ExitCode) : line;
    }
}

/// <summary>Records what would be registered and changes nothing. Used in demo sessions and tests.</summary>
public sealed class RecordingSchedulerService : ISchedulerService
{
    public bool TaskExists { get; private set; }
    public string? RunEntry { get; private set; }
    public List<string> Log { get; } = [];
    readonly string _exe;

    public RecordingSchedulerService(string exePath = @"C:\Program Files\CleanAnalog\CleanAnalog.exe") { _exe = exePath; }

    public Task<BackgroundStatus> StatusAsync(CancellationToken ct = default) =>
        Task.FromResult(new BackgroundStatus(TaskExists, RunEntry != null, RunEntry));

    public Task<BackgroundApplyResult> ApplyAsync(bool scheduleEnabled, bool launchAtLogin, CancellationToken ct = default)
    {
        var actions = new List<string>();
        if (scheduleEnabled != TaskExists)
        {
            TaskExists = scheduleEnabled;
            var args = scheduleEnabled ? BackgroundCommands.CreateTaskArgs(_exe) : BackgroundCommands.DeleteTaskArgs();
            actions.Add("schtasks " + string.Join(' ', args));
        }
        if (launchAtLogin != (RunEntry != null))
        {
            RunEntry = launchAtLogin ? BackgroundCommands.RunEntryValue(_exe) : null;
            actions.Add(launchAtLogin ? $"Run entry = {RunEntry}" : "Run entry removed");
        }
        Log.AddRange(actions);
        return Task.FromResult(new BackgroundApplyResult(actions, []));
    }
}
