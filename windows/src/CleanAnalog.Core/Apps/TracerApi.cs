using System.Text.RegularExpressions;

namespace CleanAnalog.Core.Apps;

/// <summary>
/// Install Tracker v2: watches a setup with Windows event tracing (no driver). Starting it asks
/// for administrator rights once; the user may decline, and the snapshot tracker is used then.
/// </summary>
public interface IInstallTracer
{
    /// <summary>Starts tracing into <paramref name="outputFile"/> and waits until it is ready (or declined or failed).</summary>
    Task<TracerStart> StartAsync(string outputFile, CancellationToken ct = default);
}

public sealed record TracerStart(ITraceSession? Session, bool Declined, string? Error)
{
    public bool Ready => Session != null;
}

/// <summary>A running trace.</summary>
public interface ITraceSession : IDisposable
{
    /// <summary>Tells the tracer which process is the setup.</summary>
    void SetRoot(int pid);
    /// <summary>The tracer has stopped on its own (the setup and its children have ended).</summary>
    bool Stopped { get; }
    /// <summary>Asks the tracer to stop and waits for it (at most <paramref name="timeout"/>).</summary>
    Task StopAsync(TimeSpan timeout);
    IReadOnlyList<TraceEvent> ReadEvents();
}

/// <summary>Starts a setup and says which process it is, for tracing.</summary>
public interface ITrackedLauncher
{
    /// <summary>The setup's process id and a task that ends when it exits; or an error.</summary>
    (int? Pid, Task<int?> Exited, string? Error) Start(CommandParts command);
}

/// <summary>
/// The argument rules for CleanAnalog's own elevated helper (CleanAnalog.Tracer.exe). The
/// privileged commands check them before anything runs as administrator, and the helper checks
/// them again.
/// </summary>
public static class HelperArgs
{
    public const string ExeName = "CleanAnalog.Tracer.exe";
    public const string EventPrefix = "CleanAnalog-Trace-";

    /// <summary>The helper next to CleanAnalog.exe.</summary>
    public static string DefaultExe => Path.Combine(AppContext.BaseDirectory, ExeName);

    /// <summary>%LOCALAPPDATA%\CleanAnalog: trace logs and list files must be inside it.</summary>
    public static string DefaultDataDir => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "CleanAnalog");

    static bool Plain(string p) =>
        Path.IsPathFullyQualified(p) && !p.StartsWith(@"\\", StringComparison.Ordinal) && !p.Contains("..", StringComparison.Ordinal)
        && p.IndexOfAny(['"', '*', '?', '<', '>', '|']) < 0 && p.IndexOf(':', 2) < 0 && !p.Any(char.IsControl) && p.Length < 1024;

    /// <summary>Only the helper that sits next to the app itself.</summary>
    public static string CheckExe(string exe, string appDir)
    {
        if (!Plain(exe)) throw new ArgumentException("Bad helper path");
        var expected = Path.GetFullPath(Path.Combine(appDir, ExeName));
        if (!string.Equals(Path.GetFullPath(exe), expected, StringComparison.OrdinalIgnoreCase)) throw new ArgumentException("Not CleanAnalog's own helper");
        return expected;
    }

    /// <summary>A file CleanAnalog writes or reads, strictly inside its data folder, with the given extension.</summary>
    public static string CheckDataFile(string file, string dataDir, string extension)
    {
        if (!Plain(file) || !file.EndsWith(extension, StringComparison.OrdinalIgnoreCase)) throw new ArgumentException("Bad file");
        var full = Path.GetFullPath(file);
        var root = Path.GetFullPath(dataDir).TrimEnd('\\') + "\\";
        if (!full.StartsWith(root, StringComparison.OrdinalIgnoreCase) || full.Length <= root.Length + extension.Length) throw new ArgumentException("Outside CleanAnalog's data folder");
        return full;
    }

    static readonly Regex EventName = new("^" + EventPrefix + "[0-9a-f]{32}$", RegexOptions.CultureInvariant);
    static readonly Regex Sid = new(@"^S-1-\d{1,3}(-\d{1,10}){1,14}$", RegexOptions.CultureInvariant);

    public static string CheckEventName(string name) => EventName.IsMatch(name) ? name : throw new ArgumentException("Bad stop event name");

    public static string CheckSid(string sid) => Sid.IsMatch(sid) ? sid : throw new ArgumentException("Bad user id");

    public static int CheckPid(int pid) => pid > 4 ? pid : throw new ArgumentException("Bad process id");
}
