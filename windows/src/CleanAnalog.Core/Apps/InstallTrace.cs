using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace CleanAnalog.Core.Apps;

/// <summary>What one line of a trace log says happened.</summary>
public static class TraceOps
{
    /// <summary>The tracer is watching; the setup may start.</summary>
    public const string Ready = "ready";
    /// <summary>A process that was already running when tracing began.</summary>
    public const string Running = "proc";
    public const string Start = "start";
    public const string Stop = "stop";
    /// <summary>The setup the user started (its process id).</summary>
    public const string Root = "root";
    public const string FileCreate = "fcreate";
    /// <summary>An existing file opened to be replaced (supersede or overwrite).</summary>
    public const string FileOverwrite = "fwrite";
    public const string FileDelete = "fdelete";
    public const string FileRename = "frename";
    public const string KeyCreate = "kcreate";
    public const string KeyDelete = "kdelete";
    public const string ValueSet = "vset";
    public const string ValueDelete = "vdelete";
    /// <summary>Tracing stopped. <see cref="TraceEvent.Lost"/> says how many events Windows dropped.</summary>
    public const string End = "end";
}

/// <summary>
/// One event of an Install Tracker v2 log (JSON lines). The elevated tracer writes them with DOS
/// paths and registry keys already translated ("HKLM\SOFTWARE\…", "HKCU\Software\…").
/// </summary>
public sealed record TraceEvent
{
    /// <summary>Milliseconds since tracing began.</summary>
    [JsonPropertyName("t")] public long Time { get; init; }
    [JsonPropertyName("op")] public required string Op { get; init; }
    [JsonPropertyName("pid")] public int Pid { get; init; }
    [JsonPropertyName("ppid")] public int? ParentPid { get; init; }
    /// <summary>Process image (full path when known, else the file name).</summary>
    [JsonPropertyName("img")] public string? Image { get; init; }
    [JsonPropertyName("path")] public string? Path { get; init; }
    /// <summary>Rename target, when it is known.</summary>
    [JsonPropertyName("to")] public string? NewPath { get; init; }
    [JsonPropertyName("dir")] public bool? IsDirectory { get; init; }
    [JsonPropertyName("key")] public string? Key { get; init; }
    [JsonPropertyName("val")] public string? Value { get; init; }
    [JsonPropertyName("type")] public int? ValueType { get; init; }
    /// <summary>For a value write: whether the value existed before it (null when Windows did not say).</summary>
    [JsonPropertyName("prev")] public bool? Existed { get; init; }
    [JsonPropertyName("lost")] public long? Lost { get; init; }
}

/// <summary>Reads and writes trace logs. A cut-off last line (the tracer was stopped mid-write) is skipped.</summary>
public static class TraceLog
{
    static readonly JsonSerializerOptions Json = new() { DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull };

    public static string Line(TraceEvent e) => JsonSerializer.Serialize(e, Json);

    public static TraceEvent? ParseLine(string line)
    {
        if (string.IsNullOrWhiteSpace(line)) return null;
        try { return JsonSerializer.Deserialize<TraceEvent>(line, Json); }
        catch (JsonException) { return null; }
    }

    public static IReadOnlyList<TraceEvent> Parse(IEnumerable<string> lines) => lines.Select(ParseLine).Where(e => e != null).Select(e => e!).ToList();

    /// <summary>Reads a log another process may still be writing.</summary>
    public static IReadOnlyList<TraceEvent> Read(string file)
    {
        if (!File.Exists(file)) return [];
        using var fs = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        using var r = new StreamReader(fs, Encoding.UTF8);
        var list = new List<TraceEvent>();
        while (r.ReadLine() is { } line)
            if (ParseLine(line) is { } e) list.Add(e);
        return list;
    }

    /// <summary>True once the tracer wrote its "ready" line.</summary>
    public static bool IsReady(string file)
    {
        try
        {
            if (!File.Exists(file)) return false;
            using var fs = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var r = new StreamReader(fs, Encoding.UTF8);
            for (int i = 0; i < 4000 && r.ReadLine() is { } line; i++)
                if (line.Contains("\"op\":\"ready\"", StringComparison.Ordinal)) return true;
            return false;
        }
        catch (IOException) { return false; }
        catch (UnauthorizedAccessException) { return false; }
    }
}

/// <summary>
/// Kernel file names ("\Device\HarddiskVolume3\Program Files\X") to DOS paths ("C:\Program Files\X").
/// The tracer fills the map from QueryDosDevice; tests fill it by hand.
/// </summary>
public sealed class DevicePathMap
{
    readonly List<(string Device, string Drive)> _map;

    /// <param name="devices">"C:" → "\Device\HarddiskVolume3".</param>
    public DevicePathMap(IReadOnlyDictionary<string, string> devices)
    {
        _map = devices.Where(kv => kv.Value.Length > 0)
            .Select(kv => (kv.Value.TrimEnd('\\'), kv.Key.TrimEnd('\\')))
            .OrderByDescending(x => x.Item1.Length).ToList();
    }

    /// <summary>The DOS path, or null for a file on no lettered volume (or not a file path at all).</summary>
    public string? ToDos(string? ntPath)
    {
        if (string.IsNullOrEmpty(ntPath)) return null;
        var p = ntPath;
        if (p.StartsWith(@"\??\", StringComparison.Ordinal)) p = p[4..];
        else if (p.StartsWith(@"\\?\", StringComparison.Ordinal)) p = p[4..];
        if (p.Length >= 2 && char.IsAsciiLetter(p[0]) && p[1] == ':') return Clean(char.ToUpperInvariant(p[0]) + p[1..]);
        if (p.StartsWith(@"\Device\Mup\", StringComparison.OrdinalIgnoreCase)) return null; // network shares are never traced
        foreach (var (dev, drive) in _map)
        {
            if (p.Length == dev.Length && p.Equals(dev, StringComparison.OrdinalIgnoreCase)) return drive + "\\";
            if (p.Length > dev.Length && p[dev.Length] == '\\' && p.StartsWith(dev, StringComparison.OrdinalIgnoreCase))
                return Clean(drive + p[dev.Length..]);
        }
        return null;
    }

    static string? Clean(string p)
    {
        // Alternate data streams ("file.exe:Zone.Identifier") are not files of their own.
        var colon = p.IndexOf(':', 2);
        if (colon >= 0) return null;
        return p.Length > 3 ? p.TrimEnd('\\') : p;
    }
}

/// <summary>Kernel registry names ("\REGISTRY\MACHINE\SOFTWARE\X") to "HKLM\SOFTWARE\X" or "HKCU\Software\X".</summary>
public static class NtRegistryPath
{
    /// <summary>
    /// Null for hives CleanAnalog never touches (other users, app hives, silos). HKLM\SYSTEM is
    /// returned (services are recognised there) but its keys are never removed.
    /// </summary>
    public static string? ToDisplay(string? ntPath, string userSid)
    {
        if (string.IsNullOrEmpty(ntPath)) return null;
        var p = ntPath.TrimEnd('\\');
        const string Machine = @"\REGISTRY\MACHINE\";
        const string User = @"\REGISTRY\USER\";
        if (p.StartsWith(Machine, StringComparison.OrdinalIgnoreCase)) return "HKLM\\" + p[Machine.Length..];
        if (!p.StartsWith(User, StringComparison.OrdinalIgnoreCase) || userSid.Length == 0) return null;
        var rest = p[User.Length..];
        var slash = rest.IndexOf('\\');
        var hive = slash < 0 ? rest : rest[..slash];
        var tail = slash < 0 ? "" : rest[(slash + 1)..];
        if (hive.Equals(userSid, StringComparison.OrdinalIgnoreCase)) return tail.Length == 0 ? null : "HKCU\\" + tail;
        if (hive.Equals(userSid + "_Classes", StringComparison.OrdinalIgnoreCase)) return @"HKCU\Software\Classes" + (tail.Length == 0 ? "" : "\\" + tail);
        return null;
    }

    /// <summary>"\REGISTRY\MACHINE\SOFTWARE" + "Vendor\App" → one name; a relative name that is already absolute wins.</summary>
    public static string Combine(string? baseName, string? relativeName)
    {
        var rel = relativeName ?? "";
        if (rel.StartsWith(@"\REGISTRY\", StringComparison.OrdinalIgnoreCase) || string.IsNullOrEmpty(baseName)) return rel;
        if (rel.Length == 0) return baseName;
        return baseName.TrimEnd('\\') + "\\" + rel.TrimStart('\\');
    }
}

/// <summary>Which processes belong to the install being traced.</summary>
public enum ProcessFamily
{
    /// <summary>Not part of the install.</summary>
    None,
    /// <summary>The setup the user started, or a process it started (at any depth).</summary>
    Setup,
    /// <summary>
    /// Windows Installer: msiexec.exe processes (the msiserver service and its custom-action
    /// servers) and what they start. Their work counts only while the setup is running and for a
    /// short grace period after, because the service may serve other installs too.
    /// </summary>
    Installer,
}

/// <summary>
/// Follows the setup's whole process tree from process start and stop events, so file and
/// registry changes are kept only when a process of the install made them. Process ids are
/// reused by Windows, so an id is forgotten when its process stops.
/// </summary>
public sealed class ProcessTree
{
    public static readonly string[] InstallerImages = ["msiexec.exe"];

    sealed class Node
    {
        public int Pid;
        public Node? Parent;
        public string Image = "";
        public ProcessFamily Family;
        public bool StartedDuringTrace;
        public long? Stopped;
    }

    readonly Dictionary<int, Node> _live = [];
    // Every process seen, in start order (stopped ones too), so a setup named late still finds its children.
    readonly List<Node> _all = [];
    readonly long _graceMs;
    int? _root;

    public ProcessTree(long installerGraceMs = 15_000) { _graceMs = installerGraceMs; }

    public int? Root => _root;
    /// <summary>When the last process of the setup's tree stopped (null while one runs, or before the setup is seen).</summary>
    public long? SetupEndedAt { get; private set; }
    public bool SetupAlive => _live.Values.Any(n => n.Family == ProcessFamily.Setup);
    /// <summary>Images of every process attributed to the install, in start order.</summary>
    public IReadOnlyList<string> Attributed => _all.Where(n => n.Family != ProcessFamily.None && n.StartedDuringTrace).Select(n => n.Image).ToList();

    static bool IsInstallerImage(string image) =>
        InstallerImages.Any(i => System.IO.Path.GetFileName(image).Equals(i, StringComparison.OrdinalIgnoreCase));

    /// <summary>A process that was running before tracing began.</summary>
    public void Running(int pid, string image)
    {
        var n = new Node { Pid = pid, Image = image, Family = IsInstallerImage(image) ? ProcessFamily.Installer : ProcessFamily.None };
        _live[pid] = n;
        _all.Add(n);
    }

    public void Start(int pid, int parentPid, string image, long time)
    {
        var parent = _live.GetValueOrDefault(parentPid);
        var family = ProcessFamily.None;
        if (_root == pid) family = ProcessFamily.Setup;
        else if (parent?.Family == ProcessFamily.Setup) family = ProcessFamily.Setup;
        else if (IsInstallerImage(image) || parent?.Family == ProcessFamily.Installer) family = ProcessFamily.Installer;
        var n = new Node { Pid = pid, Parent = parent, Image = image, Family = family, StartedDuringTrace = true };
        _live[pid] = n;
        _all.Add(n);
        if (family == ProcessFamily.Setup) SetupEndedAt = null;
    }

    public void Stop(int pid, long time)
    {
        if (!_live.Remove(pid, out var n)) return;
        n.Stopped = time;
        if (n.Family == ProcessFamily.Setup && !SetupAlive) SetupEndedAt = time;
    }

    /// <summary>
    /// Names the setup. Processes it already started (while the tracer did not know it yet) join
    /// its tree too, even when they have stopped again.
    /// </summary>
    public void SetRoot(int pid, long time)
    {
        _root = pid;
        // The latest process with that id that started during the trace.
        var root = _all.LastOrDefault(n => n.Pid == pid && n.StartedDuringTrace);
        if (root == null) { SetupEndedAt = null; return; }
        foreach (var n in _all.SkipWhile(n => n != root))
        {
            if (n == root || (n.Parent?.Family == ProcessFamily.Setup && n.StartedDuringTrace)) n.Family = ProcessFamily.Setup;
        }
        SetupEndedAt = SetupAlive ? null : _all.Where(n => n.Family == ProcessFamily.Setup).Max(n => n.Stopped ?? time);
    }

    public ProcessFamily FamilyOf(int pid) => _live.TryGetValue(pid, out var n) ? n.Family : ProcessFamily.None;

    /// <summary>True when the process started after tracing began (the tracer keeps its events until the setup is named).</summary>
    public bool StartedDuringTrace(int pid) => _live.TryGetValue(pid, out var n) && n.StartedDuringTrace;

    /// <summary>Whether a change made by <paramref name="pid"/> at <paramref name="time"/> belongs to the install.</summary>
    public bool Accept(int pid, long time)
    {
        if (_root == null) return false;
        return FamilyOf(pid) switch
        {
            ProcessFamily.Setup => true,
            ProcessFamily.Installer => SetupAlive || (SetupEndedAt is { } end && time <= end + _graceMs),
            _ => false,
        };
    }

    /// <summary>The tracer may stop: the setup's tree has ended and the grace period is over.</summary>
    public bool Finished(long now) => _root != null && !SetupAlive && SetupEndedAt is { } end && now > end + _graceMs;
}
