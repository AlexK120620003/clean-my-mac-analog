using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Startup;

namespace CleanAnalog.Core.Apps;

/// <summary>A value an install added to a key that already existed. Uninstall removes just this value.</summary>
/// <param name="Key">"HKLM\SOFTWARE\…" or "HKCU\Software\…".</param>
/// <param name="Name">The value name; "" is the key's default value.</param>
/// <param name="Certain">False when Windows did not say whether the value existed before (it is then never preselected).</param>
public sealed record TrackedValue(string Key, string Name, bool Certain = true)
{
    public string Display => Key + " › " + (Name.Length == 0 ? "(Default)" : Name);
}

/// <summary>Something the install changed that CleanAnalog records but never removes, and why.</summary>
public sealed record KeptItem(string Kind, string Target, string Reason);

/// <summary>
/// What one traced install did, reduced from its event log: what it created (removable) and
/// what it changed that existed before (only reported).
/// </summary>
public sealed record InstallRecord
{
    /// <summary>Topmost new folders: everything inside goes with them.</summary>
    public IReadOnlyList<string> CreatedFolders { get; init; } = [];
    /// <summary>New files that are not inside a new folder.</summary>
    public IReadOnlyList<string> CreatedFiles { get; init; } = [];
    /// <summary>New shortcuts (.lnk, .url), wherever they are. For display.</summary>
    public IReadOnlyList<string> Shortcuts { get; init; } = [];
    /// <summary>Topmost new registry keys that RegistryProtection allows.</summary>
    public IReadOnlyList<string> CreatedKeys { get; init; } = [];
    /// <summary>Values added to keys that existed before.</summary>
    public IReadOnlyList<TrackedValue> AddedValues { get; init; } = [];
    public IReadOnlyList<string> Services { get; init; } = [];
    public IReadOnlyList<string> Tasks { get; init; } = [];
    public IReadOnlyList<string> FirewallRules { get; init; } = [];
    /// <summary>Changes kept on uninstall: replaced files, changed values, Windows files, protected keys.</summary>
    public IReadOnlyList<KeptItem> Kept { get; init; } = [];
    /// <summary>Processes the changes came from (images).</summary>
    public IReadOnlyList<string> Processes { get; init; } = [];
    public int Events { get; init; }
    /// <summary>Changes made by other programs while the setup ran.</summary>
    public int OtherPrograms { get; init; }
    /// <summary>Temp files, caches, logs and similar that were left out.</summary>
    public int Noise { get; init; }
    /// <summary>Files and keys the setup created and removed again.</summary>
    public int Temporary { get; init; }
    /// <summary>Events Windows dropped (buffers full). The record may then be incomplete.</summary>
    public long Lost { get; init; }

    public int Count => CreatedFolders.Count + CreatedFiles.Count + CreatedKeys.Count + AddedValues.Count + Services.Count + Tasks.Count + FirewallRules.Count;

    /// <summary>The removable part as an <see cref="InstallDiff"/>, which the trace scan reads.</summary>
    public InstallDiff ToDiff(IReadOnlyList<string> newPrograms) => new()
    {
        AddedPaths = [.. CreatedFolders, .. CreatedFiles],
        AddedKeys = CreatedKeys,
        AddedValues = AddedValues,
        AddedServices = Services,
        AddedTasks = Tasks,
        AddedFirewallRules = FirewallRules,
        NewPrograms = newPrograms,
    };

    /// <summary>Adds services, tasks and firewall rules from a cheap before/after list (Windows services write those, not the setup).</summary>
    public InstallRecord WithLists(InstallDiff lists) => this with
    {
        Services = Services.Concat(lists.AddedServices).Distinct(StringComparer.OrdinalIgnoreCase).ToList(),
        Tasks = Tasks.Concat(lists.AddedTasks).Distinct(StringComparer.OrdinalIgnoreCase).ToList(),
        FirewallRules = FirewallRules.Concat(lists.AddedFirewallRules).Distinct(StringComparer.OrdinalIgnoreCase).ToList(),
    };
}

public sealed record ReduceOptions
{
    public required PathEnvironment Env { get; init; }
    /// <summary>The setup's process id (the app started it). Falls back to the log's "root" line.</summary>
    public int? RootPid { get; init; }
    /// <summary>CleanAnalog's own data folder: never part of an install.</summary>
    public string? OwnDataDir { get; init; }
    public long InstallerGraceMs { get; init; } = 15_000;
    /// <summary>Optional final check: paths that are gone by the end are dropped.</summary>
    public Func<string, bool>? PathExists { get; init; }
    /// <summary>Optional final check: keys that are gone by the end are dropped.</summary>
    public Func<RegKeyRef, bool>? KeyExists { get; init; }
}

/// <summary>
/// Turns raw tracer events into an <see cref="InstallRecord"/>:
/// <list type="bullet">
/// <item>only changes made by the setup's process tree (and Windows Installer while it runs) count;</item>
/// <item>files and keys created and deleted again are temporary; renames follow the file;</item>
/// <item>new folders and keys are kept topmost; files inside them go with them;</item>
/// <item>values written to keys that existed before are kept per value, when Windows says the value is new;</item>
/// <item>temp folders, prefetch, caches, logs, MSI's own data and CleanAnalog itself are noise.</item>
/// </list>
/// </summary>
public static class InstallTraceReducer
{
    public static InstallRecord Reduce(IEnumerable<TraceEvent> log, ReduceOptions o)
    {
        var list = log as IReadOnlyList<TraceEvent> ?? log.ToList();
        var tree = new ProcessTree(o.InstallerGraceMs);
        var root = o.RootPid ?? list.FirstOrDefault(e => e.Op == TraceOps.Root)?.Pid;
        if (root is { } r) tree.SetRoot(r, 0);
        var noise = new InstallNoise(o.Env, o.OwnDataDir);

        // path → is directory, in creation order
        var created = new Dictionary<string, bool>(StringComparer.OrdinalIgnoreCase);
        var order = new List<string>();
        var modified = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var systemFiles = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var tasks = new List<string>();
        var keys = new List<RegKeyRef>();
        var services = new List<string>();
        var added = new Dictionary<(string Key, string Name), TrackedValue>(new ValueComparer());
        var changed = new Dictionary<(string Key, string Name), TrackedValue>(new ValueComparer());
        int events = 0, other = 0, noiseCount = 0, temporary = 0;
        long lost = 0;

        void AddCreated(string p, bool dir)
        {
            if (!created.ContainsKey(p)) order.Add(p);
            created[p] = dir;
        }
        void RemoveCreated(string p)
        {
            if (created.TryGetValue(p, out var isDir) && !isDir) { created.Remove(p); return; }
            foreach (var c in created.Keys.Where(c => PathUtil.IsSameOrInside(c, p)).ToList()) created.Remove(c);
        }
        bool InsideCreatedFolder(string p)
        {
            for (var d = Path.GetDirectoryName(p); !string.IsNullOrEmpty(d); d = Path.GetDirectoryName(d))
                if (created.TryGetValue(d, out var isDir) && isDir) return true;
            return false;
        }
        bool InsideCreatedKey(RegKeyRef k) => keys.Any(c => c.Contains(k));

        foreach (var e in list)
        {
            switch (e.Op)
            {
                case TraceOps.Running: tree.Running(e.Pid, e.Image ?? ""); continue;
                case TraceOps.Start: tree.Start(e.Pid, e.ParentPid ?? 0, e.Image ?? "", e.Time); continue;
                case TraceOps.Stop: tree.Stop(e.Pid, e.Time); continue;
                case TraceOps.Root:
                    if (tree.Root == null) tree.SetRoot(e.Pid, e.Time);
                    continue;
                case TraceOps.End: lost += e.Lost ?? 0; continue;
                case TraceOps.Ready: continue;
            }
            events++;
            if (!tree.Accept(e.Pid, e.Time)) { other++; continue; }

            switch (e.Op)
            {
                case TraceOps.FileCreate when e.Path != null:
                {
                    var p = e.Path;
                    if (noise.Task(p) is { } task) { if (!tasks.Contains(task, StringComparer.OrdinalIgnoreCase)) tasks.Add(task); break; }
                    switch (noise.ClassifyFile(p))
                    {
                        case FileClass.Noise: noiseCount++; break;
                        case FileClass.WindowsFile: if (e.IsDirectory != true) systemFiles.Add(p); break;
                        default: AddCreated(p, e.IsDirectory == true); break;
                    }
                    break;
                }
                case TraceOps.FileOverwrite when e.Path != null:
                    if (!created.ContainsKey(e.Path) && !InsideCreatedFolder(e.Path) && noise.ClassifyFile(e.Path) == FileClass.Normal) modified.Add(e.Path);
                    break;
                case TraceOps.FileDelete when e.Path != null:
                    if (created.ContainsKey(e.Path) || InsideCreatedFolder(e.Path))
                    {
                        if (created.ContainsKey(e.Path)) temporary++;
                        RemoveCreated(e.Path);
                    }
                    systemFiles.Remove(e.Path);
                    break;
                case TraceOps.FileRename when e.Path != null:
                {
                    var from = e.Path;
                    var to = e.NewPath;
                    if (to == null || PathUtil.PathEquals(from, to)) break; // the new name is unknown
                    if (created.ContainsKey(from))
                    {
                        // Move the created item (and what is inside it) to its new name.
                        var moved = created.Where(kv => PathUtil.IsSameOrInside(kv.Key, from)).ToList();
                        RemoveCreated(from);
                        foreach (var (p, d) in moved)
                        {
                            var np = to + p[from.Length..];
                            if (noise.ClassifyFile(np) == FileClass.Normal) AddCreated(np, d);
                        }
                    }
                    else if (!InsideCreatedFolder(to) && noise.ClassifyFile(to) == FileClass.Normal)
                    {
                        // An existing file got a new name: its data was there before, so it is only reported.
                        modified.Add(to);
                    }
                    break;
                }
                case TraceOps.KeyCreate when e.Key != null:
                {
                    if (noise.ServiceName(e.Key) is { } svc) { if (!services.Contains(svc, StringComparer.OrdinalIgnoreCase)) services.Add(svc); break; }
                    if (noise.IsNoiseKey(e.Key) || RegKeyRef.Parse(e.Key) is not { } k) { noiseCount++; break; }
                    if (!InsideCreatedKey(k)) keys.Add(k);
                    break;
                }
                case TraceOps.KeyDelete when e.Key != null:
                {
                    if (RegKeyRef.Parse(e.Key) is not { } k) break;
                    var gone = keys.Where(c => k.Contains(c)).ToList();
                    if (gone.Count > 0) temporary++;
                    foreach (var g in gone) keys.Remove(g);
                    foreach (var v in added.Keys.Where(v => RegKeyRef.Parse(v.Key) is { } vk && k.Contains(vk)).ToList()) added.Remove(v);
                    break;
                }
                case TraceOps.ValueSet when e.Key != null:
                {
                    if (noise.IsNoiseKey(e.Key) || RegKeyRef.Parse(e.Key) is not { } k) { noiseCount++; break; }
                    if (InsideCreatedKey(k)) break; // goes with the new key
                    (string Key, string Name) id = (k.Display, e.Value ?? "");
                    if (added.ContainsKey(id)) break; // added earlier in this install; still ours
                    if (e.Existed == true) changed.TryAdd(id, new TrackedValue(k.Display, e.Value ?? ""));
                    else if (!changed.ContainsKey(id)) added[id] = new TrackedValue(k.Display, e.Value ?? "", Certain: e.Existed == false);
                    break;
                }
                case TraceOps.ValueDelete when e.Key != null:
                {
                    if (RegKeyRef.Parse(e.Key) is not { } k) break;
                    if (added.Remove((k.Display, e.Value ?? ""))) temporary++;
                    break;
                }
            }
        }

        // Topmost only; drop what is gone by the end.
        var kept = new List<KeptItem>();
        var folders = new List<string>();
        var files = new List<string>();
        foreach (var p in order.Where(created.ContainsKey).Distinct(StringComparer.OrdinalIgnoreCase).OrderBy(p => p.Length))
        {
            if (folders.Any(f => PathUtil.IsStrictlyInside(p, f))) continue;
            if (o.PathExists != null && !o.PathExists(p)) continue;
            if (created[p]) folders.Add(p); else files.Add(p);
        }
        // A file created at the top of a folder that was created too is covered by the folder.
        files = files.Where(f => !folders.Any(d => PathUtil.IsStrictlyInside(f, d))).ToList();
        var shortcuts = order.Where(p => created.ContainsKey(p) && !created[p] && IsShortcut(p)).Distinct(StringComparer.OrdinalIgnoreCase).ToList();

        var topKeys = new List<RegKeyRef>();
        foreach (var k in keys.OrderBy(k => k.CanonicalPath.Length))
        {
            if (topKeys.Any(t => t.Contains(k))) continue;
            if (o.KeyExists != null && !o.KeyExists(k)) continue;
            if (RegistryProtection.Check(k) is { } why) { kept.Add(new KeptItem("Registry key", k.Display, "Protected: " + why)); continue; }
            topKeys.Add(k);
        }
        var values = new List<TrackedValue>();
        foreach (var v in added.Values)
        {
            if (RegKeyRef.Parse(v.Key) is not { } vk || topKeys.Any(t => t.Contains(vk))) continue;
            if (RegistryValueProtection.Check(vk, v.Name) is { } why) { kept.Add(new KeptItem("Registry value", v.Display, "Protected: " + why)); continue; }
            values.Add(v);
        }
        foreach (var m in modified.Where(m => !created.ContainsKey(m) && !folders.Any(f => PathUtil.IsStrictlyInside(m, f))).OrderBy(m => m, StringComparer.OrdinalIgnoreCase))
            kept.Add(new KeptItem("File", m, "It existed before the install and was replaced or renamed"));
        foreach (var s in systemFiles.OrderBy(s => s, StringComparer.OrdinalIgnoreCase))
            kept.Add(new KeptItem("File", s, "A file in the Windows folder"));
        foreach (var c in changed.Values)
            kept.Add(new KeptItem("Registry value", c.Display, "It existed before the install and was changed"));

        return new InstallRecord
        {
            CreatedFolders = folders,
            CreatedFiles = files,
            Shortcuts = shortcuts,
            CreatedKeys = topKeys.Select(k => k.Display).ToList(),
            AddedValues = values,
            Services = services,
            Tasks = tasks,
            Kept = kept,
            Processes = tree.Attributed.Select(i => System.IO.Path.GetFileName(i)).Distinct(StringComparer.OrdinalIgnoreCase).ToList(),
            Events = events,
            OtherPrograms = other,
            Noise = noiseCount,
            Temporary = temporary,
            Lost = lost,
        };
    }

    static bool IsShortcut(string p) => p.EndsWith(".lnk", StringComparison.OrdinalIgnoreCase) || p.EndsWith(".url", StringComparison.OrdinalIgnoreCase);

    sealed class ValueComparer : IEqualityComparer<(string Key, string Name)>
    {
        public bool Equals((string Key, string Name) a, (string Key, string Name) b) =>
            string.Equals(a.Key, b.Key, StringComparison.OrdinalIgnoreCase) && string.Equals(a.Name, b.Name, StringComparison.OrdinalIgnoreCase);
        public int GetHashCode((string Key, string Name) v) => HashCode.Combine(v.Key.ToLowerInvariant(), v.Name.ToLowerInvariant());
    }
}

public enum FileClass { Normal, Noise, WindowsFile }

/// <summary>What an install touches that is not the program: temp files, caches, logs, Windows' own bookkeeping.</summary>
public sealed class InstallNoise(PathEnvironment env, string? ownDataDir)
{
    static readonly string[] NoiseSegments =
    [
        @"\Temp\", @"\Tmp\", @"\INetCache\", @"\INetCookies\", @"\WebCache\", @"\Microsoft\Windows\Explorer\", @"\Microsoft\Windows\Recent\",
        @"\Microsoft\Windows\Caches\", @"\Microsoft\Windows\WER\", @"\Microsoft\CLR_v4.0\UsageLogs\", @"\Microsoft\CLR_v4.0_32\UsageLogs\",
        @"\D3DSCache\", @"\NVIDIA\DXCache\", @"\NVIDIA\GLCache\", @"\AMD\DxCache\", @"\CrashDumps\", @"\Package Cache\", @"\SquirrelTemp\",
        @"\$Recycle.Bin\", @"\System Volume Information\", @"\Microsoft\Windows\INetCache\", @"\Microsoft\Windows\History\",
        @"\Microsoft\Windows\PowerShell\", @"\Microsoft\Windows\Notifications\", @"\ConnectedDevicesPlatform\", @"\Microsoft\Windows\ActionCenterCache\",
    ];

    static readonly string[] WindowsNoise =
    [
        "Prefetch", "Logs", "Temp", "Installer", "SoftwareDistribution", "ServiceProfiles", "Panther", "debug", "appcompat", "WinSxS", "assembly",
        "Microsoft.NET", "INF", "bcastdvr", "Minidump", "LiveKernelReports", "SystemTemp", @"System32\config", @"System32\LogFiles", @"System32\wbem",
        @"System32\catroot2", @"System32\sru", @"System32\DriverStore", @"System32\winevt", @"System32\WDI", @"System32\spool", @"System32\Tasks_Migrated",
        @"SysWOW64\config", @"SysWOW64\wbem",
    ];

    static readonly string[] SystemFileExtensions = [".dll", ".sys", ".exe", ".ocx", ".cpl", ".drv", ".ax", ".scr", ".ttf", ".otf", ".fon", ".ttc"];

    public FileClass ClassifyFile(string path)
    {
        if (!PathUtil.IsCleanAbsolute(path) || PathUtil.IsDriveRoot(path)) return FileClass.Noise;
        if (ownDataDir != null && PathUtil.IsSameOrInside(path, ownDataDir)) return FileClass.Noise;
        if (PathUtil.IsSameOrInside(path, env.Temp)) return FileClass.Noise;
        var withSlash = path + "\\";
        if (NoiseSegments.Any(s => withSlash.Contains(s, StringComparison.OrdinalIgnoreCase))) return FileClass.Noise;
        var name = Path.GetFileName(path);
        if (name.Equals("desktop.ini", StringComparison.OrdinalIgnoreCase) || name.Equals("thumbs.db", StringComparison.OrdinalIgnoreCase)
            || name.EndsWith(".etl", StringComparison.OrdinalIgnoreCase) || name.EndsWith(".pf", StringComparison.OrdinalIgnoreCase)
            || name.StartsWith("~$", StringComparison.Ordinal) || name.EndsWith(".tmp", StringComparison.OrdinalIgnoreCase))
            return FileClass.Noise;
        if (PathUtil.IsSameOrInside(path, env.Windows))
        {
            if (PathUtil.PathEquals(path, env.Windows)) return FileClass.Noise;
            var rel = Path.GetRelativePath(env.Windows, path);
            if (WindowsNoise.Any(n => rel.Equals(n, StringComparison.OrdinalIgnoreCase) || rel.StartsWith(n + "\\", StringComparison.OrdinalIgnoreCase))) return FileClass.Noise;
            return SystemFileExtensions.Any(x => name.EndsWith(x, StringComparison.OrdinalIgnoreCase)) ? FileClass.WindowsFile : FileClass.Noise;
        }
        // ProgramData\Microsoft (Windows' own data: WER, Search, Defender, Crypto, Start menu is handled below).
        var commonStart = FolderIndex.CommonStartMenu(env);
        if (PathUtil.IsStrictlyInside(path, Path.Combine(env.ProgramData, "Microsoft")) && !PathUtil.IsSameOrInside(path, commonStart)) return FileClass.Noise;
        return FileClass.Normal;
    }

    /// <summary>"C:\Windows\System32\Tasks\Vendor\Updater" → "\Vendor\Updater".</summary>
    public string? Task(string path)
    {
        var root = Path.Combine(env.Windows, "System32", "Tasks");
        if (!PathUtil.IsStrictlyInside(path, root)) return null;
        var rel = "\\" + Path.GetRelativePath(root, path);
        return rel.StartsWith(@"\Microsoft\", StringComparison.OrdinalIgnoreCase) ? null : rel;
    }

    static readonly string[] NoiseKeys =
    [
        @"HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer", @"HKCU\Software\Microsoft\Windows\Shell", @"HKCU\Software\Microsoft\Windows\ShellNoRoam",
        @"HKCU\Software\Classes\Local Settings", @"HKCU\Software\Microsoft\Windows NT\CurrentVersion\AppCompatFlags",
        @"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\AppCompatFlags", @"HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings",
        @"HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Internet Settings", @"HKLM\SOFTWARE\Microsoft\Tracing", @"HKLM\SOFTWARE\WOW6432Node\Microsoft\Tracing",
        @"HKLM\SOFTWARE\Microsoft\Cryptography", @"HKLM\SOFTWARE\Microsoft\SystemCertificates", @"HKCU\Software\Microsoft\SystemCertificates",
        @"HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Installer", @"HKLM\SOFTWARE\Classes\Installer", @"HKCU\Software\Microsoft\Installer",
        @"HKLM\SOFTWARE\Microsoft\Windows\Windows Error Reporting", @"HKCU\Software\Microsoft\Windows\Windows Error Reporting", @"HKLM\SOFTWARE\Microsoft\RADAR",
        @"HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Group Policy", @"HKCU\Software\Microsoft\Windows\CurrentVersion\Group Policy",
        @"HKLM\SOFTWARE\Microsoft\Windows Search", @"HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing",
        @"HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\WINEVT", @"HKCU\Software\Microsoft\Windows\CurrentVersion\CloudStore",
        @"HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Reliability", @"HKCU\Software\Microsoft\Windows\CurrentVersion\Notifications",
        @"HKCU\Software\Microsoft\Windows\CurrentVersion\PushNotifications", @"HKCU\Software\Microsoft\RestartManager", @"HKLM\SOFTWARE\Microsoft\RestartManager",
        @"HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Setup", @"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Perflib",
        @"HKLM\SOFTWARE\Microsoft\Windows Defender", @"HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Diagnostics",
        @"HKCU\Software\Microsoft\Windows\CurrentVersion\Search", @"HKCU\Software\Microsoft\Windows\CurrentVersion\UFH",
        @"HKCU\Software\Microsoft\Windows\CurrentVersion\Holographic", @"HKCU\Software\Microsoft\Windows\CurrentVersion\AppHost",
        @"HKCU\Software\CleanAnalog", @"HKLM\SOFTWARE\CleanAnalog",
    ];

    /// <summary>Keys every process touches: shell state, caches, tracing, MSI's own database, the rest of SYSTEM.</summary>
    public bool IsNoiseKey(string key)
    {
        if (key.StartsWith(@"HKLM\SYSTEM", StringComparison.OrdinalIgnoreCase)) return true;
        if (!key.StartsWith(@"HKLM\SOFTWARE", StringComparison.OrdinalIgnoreCase) && !key.StartsWith(@"HKCU\", StringComparison.OrdinalIgnoreCase)) return true;
        return NoiseKeys.Any(n => key.Equals(n, StringComparison.OrdinalIgnoreCase) || key.StartsWith(n + "\\", StringComparison.OrdinalIgnoreCase));
    }

    /// <summary>"HKLM\SYSTEM\ControlSet001\Services\ZoomCpt" (created directly, not through the service manager) → "ZoomCpt".</summary>
    public string? ServiceName(string key)
    {
        var parts = key.Split('\\');
        if (parts.Length != 5 || !parts[0].Equals("HKLM", StringComparison.OrdinalIgnoreCase) || !parts[1].Equals("SYSTEM", StringComparison.OrdinalIgnoreCase)) return null;
        if (!(parts[2].Equals("CurrentControlSet", StringComparison.OrdinalIgnoreCase) || parts[2].StartsWith("ControlSet0", StringComparison.OrdinalIgnoreCase))) return null;
        return parts[3].Equals("Services", StringComparison.OrdinalIgnoreCase) && parts[4].Length > 0 ? parts[4] : null;
    }
}

/// <summary>
/// Which single values may be removed from keys that stay. Only values under Software qualify,
/// and never in keys whose values Windows relies on (logon, debuggers, shell folders,
/// installer and servicing data, policies).
/// </summary>
public static class RegistryValueProtection
{
    static readonly string[] Denied =
    [
        @"SOFTWARE\Policies", @"SOFTWARE\Microsoft\Windows\CurrentVersion\Policies",
        @"SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon", @"SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options",
        @"SOFTWARE\Microsoft\Windows NT\CurrentVersion\Windows", @"SOFTWARE\Microsoft\Windows NT\CurrentVersion\Svchost",
        @"SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts", @"SOFTWARE\Microsoft\Windows NT\CurrentVersion\Drivers32",
        @"SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList", @"SOFTWARE\Microsoft\Windows NT\CurrentVersion\SilentProcessExit",
        @"SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Shell Folders", @"SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders",
        @"SOFTWARE\Microsoft\Windows\CurrentVersion\Installer", @"SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing",
        @"SOFTWARE\Microsoft\Windows\CurrentVersion\Authentication", @"SOFTWARE\Microsoft\Windows\CurrentVersion\SideBySide",
        @"SOFTWARE\Microsoft\Cryptography", @"SOFTWARE\Microsoft\SystemCertificates", @"SOFTWARE\Microsoft\Windows Defender",
        @"SOFTWARE\Classes\Installer", @"SOFTWARE\Microsoft\Windows\CurrentVersion\Setup",
    ];

    public static string? Check(RegKeyRef key, string valueName)
    {
        var path = key.CanonicalPath;
        if (valueName.Length > 16_383 || valueName.Any(char.IsControl)) return "Not a plain value name";
        var soft = key.Hive == RegHive.CurrentUser ? "Software" : "SOFTWARE";
        if (!(path.Equals(soft, StringComparison.OrdinalIgnoreCase) || path.StartsWith(soft + "\\", StringComparison.OrdinalIgnoreCase)))
            return "Only values under Software are removed";
        if (path.Contains("..", StringComparison.Ordinal)) return "Not a plain key";
        // The 32-bit view shares the rules of the 64-bit one.
        var plain = key.Hive == RegHive.LocalMachine && path.StartsWith(@"SOFTWARE\WOW6432Node", StringComparison.OrdinalIgnoreCase)
            ? "SOFTWARE" + path[@"SOFTWARE\WOW6432Node".Length..] : path;
        foreach (var d in Denied)
            if (plain.Equals(d, StringComparison.OrdinalIgnoreCase) || plain.StartsWith(d + "\\", StringComparison.OrdinalIgnoreCase))
                return "Windows relies on the values in this key";
        return null;
    }
}
