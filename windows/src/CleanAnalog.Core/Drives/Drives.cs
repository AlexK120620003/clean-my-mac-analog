using CleanAnalog.Core.Health;
using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Safety;

namespace CleanAnalog.Core.Drives;

public enum DriveKind { Fixed, Removable, Network, Other }

/// <summary>
/// One local drive. <see cref="Root"/> is where its files are ("D:\"); on the demo machine it is a
/// sandbox folder that stands in for the drive, while <see cref="Name"/> stays "D:".
/// </summary>
public sealed record DriveEntry
{
    /// <summary>"C:", "D:".</summary>
    public required string Name { get; init; }
    /// <summary>Folder that holds the drive's files: "D:\" (or the demo stand-in).</summary>
    public required string Root { get; init; }
    public string Label { get; init; } = "";
    public string FileSystem { get; init; } = "";
    public long Total { get; init; }
    public long Free { get; init; }
    public DriveKind Kind { get; init; } = DriveKind.Fixed;
    public bool IsSystem { get; init; }

    public long Used => Math.Max(0, Total - Free);
    public double UsedFraction => Total > 0 ? (double)Used / Total : 0;
    public double FreeFraction => Total > 0 ? (double)Free / Total : 1;
    /// <summary>Only fixed drives have a Recycle Bin; removable and network drives would delete for good.</summary>
    public bool HasRecycleBin => Kind == DriveKind.Fixed;
    /// <summary>"Local Disk (C:)", "Data (D:)".</summary>
    public string Title => $"{(string.IsNullOrWhiteSpace(Label) ? Localization.L.T(Kind == DriveKind.Removable ? "USB Drive" : "Local Disk") : Label == "Local Disk" ? Localization.L.T(Label) : Label)} ({Name})";

    /// <summary>True when <paramref name="path"/> is on this drive.</summary>
    public bool Contains(string path) => PathUtil.IsSameOrInside(path, Root);

    /// <summary>A path on this drive as the user knows it ("D:\Movies"), also for the demo stand-in.</summary>
    public string Display(string path)
    {
        if (!Contains(path)) return path;
        var rest = PathUtil.Normalize(path)[PathUtil.Normalize(Root).TrimEnd('\\').Length..].TrimStart('\\');
        return Name + "\\" + rest;
    }
}

/// <summary>The drives of this PC (or of the demo machine).</summary>
public interface IDriveList
{
    /// <summary>Ready fixed and removable drives. Network and CD drives are left out. Never throws.</summary>
    IReadOnlyList<DriveEntry> List();
}

/// <summary>A fixed list (tests).</summary>
public sealed class StaticDriveList(IEnumerable<DriveEntry> drives) : IDriveList
{
    readonly List<DriveEntry> _drives = drives.ToList();
    public IReadOnlyList<DriveEntry> List() => _drives;
}

/// <summary>
/// The demo machine: its system drive plus a fake data drive D:. Nothing real is created: D: is a
/// sandbox folder next to the demo machine (see <see cref="DemoDataRoot"/>), sizes are made up.
/// </summary>
public sealed class DemoDriveList(PathEnvironment env) : IDriveList
{
    public const long SystemTotal = 511_000_000_000, SystemFree = 61_800_000_000;
    public const long DataTotal = 1_000_000_000_000, DataFree = 386_400_000_000;

    /// <summary>Stand-in folder for the demo D: drive, a sibling of the demo machine folder.</summary>
    public static string DemoDataRoot(PathEnvironment env) =>
        Path.Combine(Path.GetDirectoryName(PathUtil.Normalize(env.SystemDrive)) ?? env.SystemDrive, "drive-D");

    public IReadOnlyList<DriveEntry> List() =>
    [
        new DriveEntry { Name = "C:", Root = env.SystemDrive, Label = "Local Disk", FileSystem = "NTFS", Total = SystemTotal, Free = SystemFree, IsSystem = true },
        new DriveEntry { Name = "D:", Root = DemoDataRoot(env), Label = "Data", FileSystem = "NTFS", Total = DataTotal, Free = DataFree },
    ];
}

public static class DriveFilter
{
    /// <summary>
    /// Fixed drives with a size, system drive first, then by letter. Removable drives only when
    /// asked (they have no Recycle Bin, so nothing on them can be removed safely).
    /// </summary>
    public static List<DriveEntry> Local(IEnumerable<DriveEntry> drives, bool includeRemovable = false) =>
        drives.Where(d => d.Total > 0 && (d.Kind == DriveKind.Fixed || (includeRemovable && d.Kind == DriveKind.Removable)))
            .GroupBy(d => d.Name, StringComparer.OrdinalIgnoreCase).Select(g => g.First())
            .OrderByDescending(d => d.IsSystem).ThenBy(d => d.Name, StringComparer.OrdinalIgnoreCase).ToList();

    /// <summary>
    /// The drive that most needs space: the worst free-space level, and among equals the system
    /// drive, otherwise the one with the smallest free share. Null for an empty list.
    /// </summary>
    public static DriveEntry? Fullest(IEnumerable<DriveEntry> drives, HealthThresholds? t = null)
    {
        var list = drives.Where(d => d.Total > 0).ToList();
        if (list.Count == 0) return null;
        var worst = list.Max(d => DiskLevels.Of(d.Free, d.Total, t));
        var at = list.Where(d => DiskLevels.Of(d.Free, d.Total, t) == worst).ToList();
        return at.FirstOrDefault(d => d.IsSystem) ?? at.MinBy(d => d.FreeFraction);
    }

    /// <summary>The drive that holds <paramref name="path"/> (the deepest root wins), if listed.</summary>
    public static DriveEntry? Of(IEnumerable<DriveEntry> drives, string path) =>
        drives.Where(d => d.Contains(path)).MaxBy(d => d.Root.Length);
}

/// <summary>
/// Which folders of a non-system drive hold the user's own files: every top folder except the
/// system, app and recovery folders Windows and stores put there. The drive root itself is never
/// a root, so a file straight in it is shown but cannot be removed.
/// </summary>
public static class DriveFolders
{
    static readonly HashSet<string> SkippedTop = new(StringComparer.OrdinalIgnoreCase)
    {
        "$Recycle.Bin", "System Volume Information", "Recovery", "$WinREAgent", "$SysReset", "$Windows.~BT", "$Windows.~WS",
        "$GetCurrent", "$AV_ASW", "Boot", "EFI", "Config.Msi", "MSOCache", "PerfLogs", "Windows", "Windows.old",
        "Program Files", "Program Files (x86)", "ProgramData", "WindowsApps", "WpSystem", "XboxGames", "Users", "Documents and Settings",
        "SteamLibrary", "Epic Games", "OneDriveTemp",
    };

    static readonly HashSet<string> SkippedRootFiles = new(StringComparer.OrdinalIgnoreCase)
    {
        "pagefile.sys", "hiberfil.sys", "swapfile.sys", "DumpStack.log", "DumpStack.log.tmp", "bootmgr", "BOOTNXT",
    };

    /// <summary>Folders that never count as user files anywhere on a drive (checked on every segment).</summary>
    static readonly HashSet<string> NeverInside = new(StringComparer.OrdinalIgnoreCase)
    {
        "$Recycle.Bin", "System Volume Information", "WindowsApps", "$WinREAgent",
    };

    public static bool IsSkippedTopFolder(string name) =>
        SkippedTop.Contains(name) || name.StartsWith('.') || name.StartsWith("Program Files", StringComparison.OrdinalIgnoreCase);

    public static bool IsSkippedRootFile(string name) => SkippedRootFiles.Contains(name);

    /// <summary>True when any folder on the way to <paramref name="path"/> is a system folder like $Recycle.Bin.</summary>
    public static bool HasProtectedSegment(string path) =>
        PathUtil.Normalize(path).Split('\\', StringSplitOptions.RemoveEmptyEntries).Any(NeverInside.Contains);

    /// <summary>
    /// The top folders of <paramref name="drive"/> to search. Leaves out system and app folders,
    /// hidden, system and dot folders, links, folders that hold the user folder (searched on its
    /// own), exclusions, and anything the policy calls shallow.
    /// </summary>
    public static List<string> ScanRoots(DriveEntry drive, PathEnvironment env, SafetyPolicy policy, Func<string, IEnumerable<(string Name, FileAttributes Attributes)>>? list = null)
    {
        list ??= ListDirectories;
        var outp = new List<string>();
        IEnumerable<(string Name, FileAttributes Attributes)> entries;
        try { entries = list(drive.Root).ToList(); }
        catch { return outp; }
        foreach (var (name, attrs) in entries)
        {
            if (IsSkippedTopFolder(name)) continue;
            if ((attrs & (FileAttributes.Hidden | FileAttributes.System | FileAttributes.ReparsePoint)) != 0) continue;
            var full = Path.Combine(drive.Root, name);
            if (policy.IsShallow(full)) continue;
            if (PathUtil.IsSameOrInside(env.UserProfile, full)) continue;
            if (policy.Exclusions.Any(x => PathUtil.IsSameOrInside(full, x))) continue;
            outp.Add(full);
        }
        outp.Sort(StringComparer.OrdinalIgnoreCase);
        return outp;
    }

    static IEnumerable<(string, FileAttributes)> ListDirectories(string root) =>
        new DirectoryInfo(root).EnumerateDirectories().Select(d => (d.Name, d.Attributes));

    /// <summary>Known folders (Documents, Videos…) moved out of the user folder, e.g. to D:\Media.</summary>
    public static List<string> MovedKnownFolders(PathEnvironment env) =>
        new[] { env.Documents, env.Desktop, env.Downloads, env.Pictures, env.Videos, env.Music }
            .Where(p => !string.IsNullOrEmpty(p) && !PathUtil.IsSameOrInside(p, env.UserProfile))
            .Distinct(StringComparer.OrdinalIgnoreCase).ToList();
}
