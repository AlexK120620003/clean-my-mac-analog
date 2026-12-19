using System.Text.Json;
using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Startup;

namespace CleanAnalog.Core.Apps;

/// <summary>
/// What the PC looked like at one moment, cheaply: folder and shortcut names (no file contents),
/// registry key names, service names, scheduled task paths and firewall rule ids.
/// </summary>
public sealed record InstallSnapshot
{
    public DateTimeOffset Taken { get; init; } = DateTimeOffset.Now;
    public IReadOnlyList<string> Paths { get; init; } = [];
    public IReadOnlyList<string> Keys { get; init; } = [];
    public IReadOnlyList<string> Services { get; init; } = [];
    public IReadOnlyList<string> Tasks { get; init; } = [];
    public IReadOnlyList<string> FirewallRules { get; init; } = [];
    /// <summary>Uninstall entries ("HKLM64\key") so the new program can be told apart.</summary>
    public IReadOnlyList<string> UninstallIds { get; init; } = [];
}

/// <summary>What appeared between two snapshots: only things that did not exist before.</summary>
public sealed record InstallDiff
{
    public IReadOnlyList<string> AddedPaths { get; init; } = [];
    public IReadOnlyList<string> AddedKeys { get; init; } = [];
    public IReadOnlyList<string> AddedServices { get; init; } = [];
    public IReadOnlyList<string> AddedTasks { get; init; } = [];
    public IReadOnlyList<string> AddedFirewallRules { get; init; } = [];
    public IReadOnlyList<string> NewPrograms { get; init; } = [];
    /// <summary>Install Tracker v2 only: values added to keys that existed before (removed one by one).</summary>
    public IReadOnlyList<TrackedValue> AddedValues { get; init; } = [];
    public bool IsEmpty => AddedPaths.Count + AddedKeys.Count + AddedServices.Count + AddedTasks.Count + AddedFirewallRules.Count + NewPrograms.Count + AddedValues.Count == 0;
    public int Count => AddedPaths.Count + AddedKeys.Count + AddedServices.Count + AddedTasks.Count + AddedFirewallRules.Count + AddedValues.Count;
}

/// <summary>A tracked installation, stored per program.</summary>
public sealed record TrackedInstall
{
    public required string AppId { get; init; }
    public required string Name { get; init; }
    public string? Installer { get; init; }
    public DateTimeOffset Installed { get; init; } = DateTimeOffset.Now;
    public required InstallDiff Diff { get; init; }
    /// <summary>"trace" (Install Tracker v2, event tracing) or "snapshot" (before-and-after lists).</summary>
    public string Method { get; init; } = "snapshot";
    /// <summary>The full traced record, with what was only reported (v2 only).</summary>
    public InstallRecord? Record { get; init; }
}

/// <summary>
/// Install Tracker without a driver: a snapshot before the installer runs, one after, and the
/// difference kept per program, so a later uninstall knows exactly what the installer created.
/// Things another program changed during the install can slip in, so every tracked item still
/// passes the same protection rules and the user's review.
/// </summary>
public static class InstallTracker
{
    public const int MaxEntries = 400_000;

    public sealed record Sources(PathEnvironment Env, IRegistryReader Registry, IReadOnlyList<string>? Services, IReadOnlyList<TaskInfo>? Tasks,
        IReadOnlyList<FirewallRule>? FirewallRules);

    /// <summary>Folders an installer writes to, with how deep their folder tree is listed.</summary>
    public static IReadOnlyList<(string Root, int Depth, bool Files)> FileRoots(PathEnvironment env) =>
    [
        (env.ProgramFiles, 2, false),
        (env.ProgramFilesX86, 2, false),
        (env.ProgramData, 2, false),
        (env.RoamingAppData, 2, false),
        (env.LocalAppData, 2, false),
        (Path.Combine(env.LocalAppData, "Programs"), 1, false),
        (Path.Combine(env.UserProfile, "AppData", "LocalLow"), 1, false),
        (FolderIndex.StartMenu(env), 2, true),
        (FolderIndex.CommonStartMenu(env), 2, true),
        (env.Desktop, 0, true),
        (Path.Combine(Path.GetDirectoryName(env.UserProfile) ?? env.UserProfile, "Public", "Desktop"), 0, true),
    ];

    static readonly (RegHive Hive, string Path, RegView View, int Depth)[] KeyRoots =
    [
        (RegHive.CurrentUser, "Software", RegView.Default, 2),
        (RegHive.LocalMachine, "SOFTWARE", RegView.Registry64, 2),
        (RegHive.LocalMachine, "SOFTWARE", RegView.Registry32, 2),
        (RegHive.CurrentUser, @"Software\Microsoft\Windows\CurrentVersion\Uninstall", RegView.Default, 1),
        (RegHive.LocalMachine, UninstallEntryParser.UninstallPath, RegView.Registry64, 1),
        (RegHive.LocalMachine, UninstallEntryParser.UninstallPath, RegView.Registry32, 1),
        (RegHive.CurrentUser, @"Software\Microsoft\Windows\CurrentVersion\App Paths", RegView.Default, 1),
        (RegHive.LocalMachine, @"SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths", RegView.Registry64, 1),
        (RegHive.CurrentUser, @"Software\Classes", RegView.Default, 1),
        (RegHive.LocalMachine, @"SOFTWARE\Classes", RegView.Registry64, 1),
        (RegHive.CurrentUser, @"Software\Classes\CLSID", RegView.Default, 1),
        (RegHive.LocalMachine, @"SOFTWARE\Classes\CLSID", RegView.Registry64, 1),
        (RegHive.LocalMachine, @"SOFTWARE\Classes\CLSID", RegView.Registry32, 1),
    ];

    /// <summary>Only the cheap lists (programs, services, tasks, firewall rules), no folder or key walk. Install Tracker v2 adds them to its trace.</summary>
    public static InstallSnapshot TakeLists(Sources s, CancellationToken ct = default) => new()
    {
        Services = s.Services?.ToList() ?? [],
        Tasks = s.Tasks?.Select(t => t.Path).ToList() ?? [],
        FirewallRules = s.FirewallRules?.Select(r => r.Id).ToList() ?? [],
        UninstallIds = new AppInventory(s.Registry, null).Read(ct).Apps.Select(a => a.Id).ToList(),
    };

    public static InstallSnapshot Take(Sources s, CancellationToken ct = default)
    {
        var paths = new List<string>();
        foreach (var (root, depth, files) in FileRoots(s.Env))
        {
            ct.ThrowIfCancellationRequested();
            if (!Directory.Exists(root)) continue;
            List(root, depth, files, paths, ct);
        }
        var keys = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var (hive, path, view, depth) in KeyRoots)
        {
            ct.ThrowIfCancellationRequested();
            Keys(s.Registry, RegKeyRef.Of(hive, path, view), depth, keys);
        }
        var uninstall = new AppInventory(s.Registry, null).Read(ct).Apps.Select(a => a.Id).ToList();
        return new InstallSnapshot
        {
            Paths = paths,
            Keys = keys.ToList(),
            Services = s.Services?.ToList() ?? [],
            Tasks = s.Tasks?.Select(t => t.Path).ToList() ?? [],
            FirewallRules = s.FirewallRules?.Select(r => r.Id).ToList() ?? [],
            UninstallIds = uninstall,
        };
    }

    static void List(string dir, int depth, bool files, List<string> into, CancellationToken ct)
    {
        if (into.Count > MaxEntries) return;
        IEnumerable<FileSystemInfo> entries;
        try { entries = new DirectoryInfo(dir).EnumerateFileSystemInfos().ToList(); }
        catch { return; }
        foreach (var e in entries)
        {
            ct.ThrowIfCancellationRequested();
            if ((e.Attributes & FileAttributes.ReparsePoint) != 0) continue;
            bool isDir = (e.Attributes & FileAttributes.Directory) != 0;
            if (!isDir && !files) continue;
            if (!isDir && files && !e.Name.EndsWith(".lnk", StringComparison.OrdinalIgnoreCase) && !e.Name.EndsWith(".url", StringComparison.OrdinalIgnoreCase)) continue;
            into.Add(e.FullName);
            if (isDir && depth > 0) List(e.FullName, depth - 1, files, into, ct);
        }
    }

    static void Keys(IRegistryReader reg, RegKeyRef key, int depth, HashSet<string> into)
    {
        if (into.Count > MaxEntries || depth <= 0) return;
        foreach (var n in reg.SubKeyNames(key.Hive, key.Path, key.View) ?? [])
        {
            var child = key.Child(n);
            into.Add(child.Display);
            Keys(reg, child, depth - 1, into);
        }
    }

    /// <summary>Folders that installers do not own even when they appear during one.</summary>
    static readonly string[] NoiseNames = ["Temp", "Tmp", "CrashDumps", "Microsoft", "Packages", "D3DSCache", "Package Cache", "Installer", "SquirrelTemp"];

    public static InstallDiff Diff(InstallSnapshot before, InstallSnapshot after, PathEnvironment env)
    {
        static HashSet<string> Set(IEnumerable<string> x) => new(x, StringComparer.OrdinalIgnoreCase);
        var bp = Set(before.Paths);
        // Only the topmost new folder: "Program Files\Vendor" covers "Program Files\Vendor\App".
        var added = after.Paths.Where(p => !bp.Contains(p)).OrderBy(p => p.Length).ToList();
        var top = new List<string>();
        foreach (var p in added)
        {
            if (top.Any(t => PathUtil.IsStrictlyInside(p, t))) continue;
            if (IsNoise(p, env)) continue;
            top.Add(p);
        }
        var bk = Set(before.Keys);
        var keys = new List<string>();
        foreach (var k in after.Keys.Where(k => !bk.Contains(k)).OrderBy(k => k.Length))
        {
            if (keys.Any(t => k.StartsWith(t + "\\", StringComparison.OrdinalIgnoreCase))) continue;
            if (RegKeyRef.Parse(k) is not { } r || RegistryProtection.Check(r) != null) continue;
            keys.Add(k);
        }
        var bs = Set(before.Services);
        var bt = Set(before.Tasks);
        var bf = Set(before.FirewallRules);
        var bu = Set(before.UninstallIds);
        return new InstallDiff
        {
            AddedPaths = top,
            AddedKeys = keys,
            AddedServices = after.Services.Where(s => !bs.Contains(s)).ToList(),
            AddedTasks = after.Tasks.Where(t => !bt.Contains(t) && !t.StartsWith(@"\Microsoft\", StringComparison.OrdinalIgnoreCase)).ToList(),
            AddedFirewallRules = after.FirewallRules.Where(f => !bf.Contains(f)).ToList(),
            NewPrograms = after.UninstallIds.Where(u => !bu.Contains(u)).ToList(),
        };
    }

    static bool IsNoise(string path, PathEnvironment env)
    {
        foreach (var (root, _, _) in FileRoots(env).OrderByDescending(r => r.Root.Length))
        {
            if (!PathUtil.IsStrictlyInside(path, root)) continue;
            var first = Path.GetRelativePath(root, path).Split('\\')[0];
            if (NoiseNames.Any(n => n.Equals(first, StringComparison.OrdinalIgnoreCase))) return true;
            if (first.Equals("CleanAnalog", StringComparison.OrdinalIgnoreCase)) return true;
            if (PathUtil.IsSameOrInside(path, env.Temp)) return true;
            return false;
        }
        return true;
    }
}

/// <summary>Tracked installs on disk: one JSON file per program under the module data folder.</summary>
public sealed class TrackedInstallStore(string folder)
{
    static readonly JsonSerializerOptions Options = new() { WriteIndented = true };

    public string Folder => folder;

    static string FileName(string appId)
    {
        var safe = new string(appId.Select(c => char.IsLetterOrDigit(c) || c is '-' or '_' or '.' ? c : '_').ToArray());
        return safe.Length > 120 ? safe[..120] : safe;
    }

    public void Save(TrackedInstall t)
    {
        Directory.CreateDirectory(folder);
        File.WriteAllText(Path.Combine(folder, FileName(t.AppId) + ".json"), JsonSerializer.Serialize(t, Options));
    }

    public TrackedInstall? Load(string appId)
    {
        var p = Path.Combine(folder, FileName(appId) + ".json");
        try { return File.Exists(p) ? JsonSerializer.Deserialize<TrackedInstall>(File.ReadAllText(p), Options) : null; }
        catch { return null; }
    }

    public IReadOnlyList<TrackedInstall> All()
    {
        if (!Directory.Exists(folder)) return [];
        var list = new List<TrackedInstall>();
        foreach (var f in Directory.EnumerateFiles(folder, "*.json"))
        {
            try { if (JsonSerializer.Deserialize<TrackedInstall>(File.ReadAllText(f), Options) is { } t) list.Add(t); } catch { }
        }
        return list;
    }

    public void Forget(string appId)
    {
        var p = Path.Combine(folder, FileName(appId) + ".json");
        if (File.Exists(p)) File.Delete(p);
    }
}
