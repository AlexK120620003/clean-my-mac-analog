using System.Globalization;
using System.Text.Json;
using System.Text.Json.Serialization;
using CleanAnalog.Core.DiskMap;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Paths;

namespace CleanAnalog.Core.DiskHistory;

// Disk History (spec 13): how free space on the system drive changed over time, and which
// folders took it. A cheap free-space sample every hour and, about once a day, the sizes of
// the big folders. Comparing two folder samples answers "what grew". Everything stays local.

/// <summary>One reading of the system drive. Folder sizes are present only on folder samples.</summary>
public sealed record DiskSample
{
    public DateTimeOffset Date { get; init; }
    public long Free { get; init; }
    public long Total { get; init; }
    /// <summary>Bytes on disk per absolute path (folders and big files of at least 100 MB). Null for a free-space-only sample.</summary>
    public Dictionary<string, long>? Folders { get; init; }
    /// <summary>The roots the folder sizes cover. A path is compared only when both samples cover it.</summary>
    public List<string>? Roots { get; init; }
    /// <summary>"walk" (daily check), "spaceMap" (a Space Map scan) or "fileDates" (reconstructed).</summary>
    public string? Source { get; init; }
    /// <summary>Reconstructed from file dates rather than measured at the time.</summary>
    public bool? Estimated { get; init; }
    /// <summary>
    /// Free and total bytes of the other fixed drives at the same moment, by drive name ("D:").
    /// Free, Total and Folders above are always the system drive's, so older files (without this
    /// field) read the same and older builds ignore it.
    /// </summary>
    public Dictionary<string, DriveReading>? Drives { get; init; }

    [JsonIgnore] public bool IsEstimated => Estimated == true;
    [JsonIgnore] public bool HasFolders => Folders != null && Roots is { Count: > 0 };

    /// <summary>Folder lookups are case-insensitive, like Windows paths.</summary>
    public DiskSample WithCaseInsensitiveFolders() => Folders == null || Folders.Comparer == StringComparer.OrdinalIgnoreCase
        ? this
        : this with { Folders = new Dictionary<string, long>(Folders, StringComparer.OrdinalIgnoreCase) };
}

/// <summary>One drive's free and total bytes inside a <see cref="DiskSample"/>.</summary>
public sealed record DriveReading(long Free, long Total);

/// <summary>Turns the stored samples into the history of one drive.</summary>
public static class DriveHistory
{
    /// <summary>Names of the other drives that appear in any sample, sorted.</summary>
    public static List<string> Names(IEnumerable<DiskSample> samples) =>
        samples.Where(s => s.Drives != null).SelectMany(s => s.Drives!.Keys)
            .Distinct(StringComparer.OrdinalIgnoreCase).OrderBy(n => n, StringComparer.OrdinalIgnoreCase).ToList();

    /// <summary>
    /// Free-space-only samples of drive <paramref name="name"/>: one per stored sample that has a
    /// reading of it. Null or the system drive's name returns the samples unchanged.
    /// </summary>
    public static List<DiskSample> For(IEnumerable<DiskSample> samples, string? name, string? systemName = null)
    {
        if (name == null || (systemName != null && string.Equals(name, systemName, StringComparison.OrdinalIgnoreCase))) return samples.ToList();
        var outp = new List<DiskSample>();
        foreach (var s in samples)
        {
            if (s.Drives == null) continue;
            var hit = s.Drives.FirstOrDefault(kv => string.Equals(kv.Key, name, StringComparison.OrdinalIgnoreCase));
            if (hit.Value is not { } r || r.Total <= 0) continue;
            outp.Add(new DiskSample { Date = s.Date, Free = r.Free, Total = r.Total, Estimated = s.Estimated });
        }
        return outp;
    }
}

public interface IDiskHistoryStore
{
    List<DiskSample> Load();
    void Append(DiskSample sample);
    void ReplaceAll(IEnumerable<DiskSample> samples);
}

/// <summary>JSON Lines, one sample per line, oldest first. A damaged line is skipped, never fatal.</summary>
public sealed class JsonlDiskHistoryStore : IDiskHistoryStore
{
    static readonly JsonSerializerOptions Options = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
    };
    readonly object _lock = new();

    public JsonlDiskHistoryStore(string filePath) { FilePath = filePath; }
    public string FilePath { get; }

    public List<DiskSample> Load()
    {
        var list = new List<DiskSample>();
        string[] lines;
        lock (_lock)
        {
            if (!File.Exists(FilePath)) return list;
            try { lines = File.ReadAllLines(FilePath); } catch { return list; }
        }
        foreach (var line in lines)
        {
            if (string.IsNullOrWhiteSpace(line)) continue;
            try
            {
                var s = JsonSerializer.Deserialize<DiskSample>(line, Options);
                if (s != null) list.Add(s.WithCaseInsensitiveFolders());
            }
            catch (JsonException) { }
        }
        list.Sort((a, b) => a.Date.CompareTo(b.Date));
        return list;
    }

    public void Append(DiskSample sample)
    {
        var line = JsonSerializer.Serialize(sample, Options);
        lock (_lock)
        {
            Directory.CreateDirectory(Path.GetDirectoryName(FilePath)!);
            File.AppendAllText(FilePath, line + "\n");
        }
    }

    public void ReplaceAll(IEnumerable<DiskSample> samples)
    {
        var text = string.Concat(samples.OrderBy(s => s.Date).Select(s => JsonSerializer.Serialize(s, Options) + "\n"));
        lock (_lock)
        {
            Directory.CreateDirectory(Path.GetDirectoryName(FilePath)!);
            var tmp = FilePath + ".tmp";
            File.WriteAllText(tmp, text);
            File.Move(tmp, FilePath, true);
        }
    }
}

public sealed class InMemoryDiskHistoryStore(IEnumerable<DiskSample>? initial = null) : IDiskHistoryStore
{
    readonly List<DiskSample> _samples = (initial ?? []).OrderBy(s => s.Date).ToList();
    public List<DiskSample> Load() { lock (_samples) return _samples.ToList(); }
    public void Append(DiskSample s) { lock (_samples) { _samples.Add(s); _samples.Sort((a, b) => a.Date.CompareTo(b.Date)); } }
    public void ReplaceAll(IEnumerable<DiskSample> s) { lock (_samples) { _samples.Clear(); _samples.AddRange(s.OrderBy(x => x.Date)); } }
}

/// <summary>When to record what. Pure, so the app's timer and the tests agree.</summary>
public static class DiskHistoryPolicy
{
    public static readonly TimeSpan FreeInterval = TimeSpan.FromHours(1);
    public static readonly TimeSpan FolderInterval = TimeSpan.FromHours(20);
    public const long DropTrigger = 2_000_000_000;
    public const long BigDropTrigger = 5_000_000_000;
    public static readonly TimeSpan MinFolderGap = TimeSpan.FromHours(1);

    public static bool NeedsFreeSample(DateTimeOffset? last, DateTimeOffset now) =>
        last is not { } l || now - l >= FreeInterval - TimeSpan.FromMinutes(1);

    /// <summary>About once a day on mains power; sooner when free space fell 2 GB (5 GB even on battery); never twice within an hour.</summary>
    public static bool NeedsFolderCheck(DiskSample? lastFolder, long freeNow, bool onBattery, DateTimeOffset now)
    {
        if (lastFolder == null) return !onBattery;
        var age = now - lastFolder.Date;
        if (age < MinFolderGap) return false;
        var drop = lastFolder.Free - freeNow;
        if (drop >= BigDropTrigger) return true;
        if (onBattery) return false;
        return age >= FolderInterval || drop >= DropTrigger;
    }

    /// <summary>
    /// Keeps the file small: everything from the last 14 days; older free-only samples one per
    /// day; folder samples daily for 120 days, then one per week; nothing older than two years.
    /// </summary>
    public static List<DiskSample> Prune(IEnumerable<DiskSample> samples, DateTimeOffset now)
    {
        var recent = now.AddDays(-14);
        var folderDaily = now.AddDays(-120);
        var oldest = now.AddDays(-730);
        var keep = new List<DiskSample>();
        var freeDay = new Dictionary<DateTime, int>();
        var folderDay = new Dictionary<DateTime, int>();
        var folderWeek = new Dictionary<string, int>();
        foreach (var s in samples.OrderBy(s => s.Date))
        {
            if (s.Date < oldest) continue;
            if (s.Date >= recent) { keep.Add(s); continue; }
            var day = s.Date.LocalDateTime.Date;
            if (s.HasFolders)
            {
                if (s.Date >= folderDaily)
                {
                    if (folderDay.TryGetValue(day, out var i)) keep[i] = s; else { folderDay[day] = keep.Count; keep.Add(s); }
                }
                else
                {
                    var week = $"{ISOWeek.GetYear(day)}-{ISOWeek.GetWeekOfYear(day)}";
                    if (folderWeek.TryGetValue(week, out var i)) keep[i] = s; else { folderWeek[week] = keep.Count; keep.Add(s); }
                }
            }
            else
            {
                if (folderDay.ContainsKey(day)) continue; // a folder sample of that day carries a free reading
                if (freeDay.TryGetValue(day, out var i)) keep[i] = s; else { freeDay[day] = keep.Count; keep.Add(s); }
            }
        }
        return keep.OrderBy(s => s.Date).ToList();
    }
}

/// <summary>Folder sizes for a sample, taken from a walked tree.</summary>
public static class FolderSizes
{
    public const long MinBytes = 100_000_000;
    public const int MaxDepth = 8;

    /// <summary>Every folder and big file of at least <paramref name="minBytes"/> down to <paramref name="maxDepth"/>, by absolute path. The root is included.</summary>
    public static Dictionary<string, long> Collect(DiskTree tree, long minBytes = MinBytes, int maxDepth = MaxDepth)
    {
        var outp = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);
        outp[tree.RootPath] = tree.TotalSize;
        var stack = new Stack<(DiskNode Node, string Path, int Depth)>();
        stack.Push((tree.Root, tree.RootPath, 0));
        while (stack.Count > 0)
        {
            var (node, path, depth) = stack.Pop();
            if (depth >= maxDepth) continue;
            foreach (var c in node.Children)
            {
                if (c.Size < minBytes || c.Kind is DiskNodeKind.SmallFiles or DiskNodeKind.NoAccess) continue;
                var p = Path.Combine(path, c.Name);
                outp[p] = c.Size;
                if (c.Kind == DiskNodeKind.Directory) stack.Push((c, p, depth + 1));
            }
        }
        return outp;
    }

    /// <summary>A folder sample from several trees. Trees nested in another one are skipped (the outer one has their sizes).</summary>
    public static DiskSample Sample(IEnumerable<DiskTree> trees, long free, long total, DateTimeOffset date, string source)
    {
        var roots = new List<string>();
        var folders = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);
        foreach (var t in trees.OrderBy(t => t.RootPath.Length))
        {
            if (roots.Any(r => PathUtil.IsSameOrInside(t.RootPath, r))) continue;
            roots.Add(t.RootPath);
            foreach (var (k, v) in Collect(t)) folders.TryAdd(k, v);
        }
        return new DiskSample { Date = date, Free = free, Total = total, Folders = folders, Roots = roots, Source = source };
    }

    /// <summary>Roots of the daily check: the user folder and the shared program folders.</summary>
    public static List<string> DefaultRoots(PathEnvironment env) =>
        new[] { env.UserProfile, env.ProgramFiles, env.ProgramFilesX86, env.ProgramData }
            .Where(p => !string.IsNullOrEmpty(p)).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
}

/// <summary>Friendly names for well-known folders ("WinSxS" -> "Windows component store").</summary>
public static class DiskHistoryNames
{
    static readonly Dictionary<string, string> Known = new(StringComparer.OrdinalIgnoreCase)
    {
        ["AppData"] = "App data",
        ["Program Files"] = "Programs",
        ["Program Files (x86)"] = "Programs (32-bit)",
        ["ProgramData"] = "Shared app data",
        ["WinSxS"] = "Windows component store",
        ["SoftwareDistribution"] = "Windows Update files",
        ["Installer"] = "Windows Installer cache",
        ["$Recycle.Bin"] = "Recycle Bin",
        ["Temp"] = "Temporary files",
        ["CrashDumps"] = "Crash dumps",
        ["Packages"] = "Store app data",
        ["MobileSync"] = "iPhone and iPad backups",
        ["OneDrive"] = "OneDrive",
        ["node_modules"] = "node_modules",
        [".nuget"] = "NuGet packages",
        [".gradle"] = "Gradle cache",
        ["npm-cache"] = "npm cache",
        [".cargo"] = "Cargo",
        [".ollama"] = "Ollama models",
        ["huggingface"] = "Hugging Face models",
        ["Docker"] = "Docker",
        ["docker_data.vhdx"] = "Docker disk image",
        ["ext4.vhdx"] = "WSL disk image",
        ["Steam"] = "Steam",
        ["steamapps"] = "Steam games",
        [".claude"] = "Claude Code",
        ["worktrees"] = "Git worktrees",
        ["Code Cache"] = "Code cache",
        ["Cache"] = "Cache",
    };

    /// <summary>Folders whose insides are machine-made: a change is reported on the folder above.</summary>
    static readonly HashSet<string> Opaque = new(StringComparer.OrdinalIgnoreCase)
    {
        "Data", "vms", "Devices", "Symbols", "System32", "Images", "Resources", "default", "files", "storage", "tmp",
        "lib", "objects", "blobs", "x64", "x86", "amd64", "arm64", "Cache_Data", "entries",
    };

    static readonly HashSet<string> Generic = new(StringComparer.OrdinalIgnoreCase)
    {
        "Data", "vms", "default", "files", "storage", "Local", "Roaming", "LocalLow", "User Data", "Support", "tmp",
        "Resources", "Images", "Devices", "Backup", "Symbols", "lib", "Programs", "Application", "bin", "Cache_Data",
    };

    public static bool IsMeaningful(string path)
    {
        var last = Path.GetFileName(path.TrimEnd('\\'));
        if (Known.ContainsKey(last)) return true;
        if (Opaque.Contains(last) || (last.Length > 0 && last.All(char.IsAsciiDigit))) return false;
        if (last.TakeWhile(char.IsAsciiHexDigit).Count() >= 20) return false;
        return !IsGuid(last);
    }

    static bool IsGuid(string s) => s.Trim('{', '}').Length == 36 && s.Count(c => c == '-') == 4;

    public static string Name(string path, PathEnvironment env)
    {
        if (PathUtil.PathEquals(path, env.UserProfile)) return L.T("User folder");
        if (PathUtil.IsDriveRoot(path)) return L.T("System drive");
        var current = path.TrimEnd('\\');
        var last = Path.GetFileName(current);
        while ((Generic.Contains(last) || last.All(char.IsAsciiDigit) || IsGuid(last)) && !Known.ContainsKey(last))
        {
            var parent = Path.GetDirectoryName(current);
            if (parent == null || PathUtil.IsDriveRoot(parent) || PathUtil.PathEquals(parent, env.UserProfile)) break;
            current = parent;
            last = Path.GetFileName(current);
        }
        if (Known.TryGetValue(last, out var known)) return L.T(known);
        return last;
    }
}
