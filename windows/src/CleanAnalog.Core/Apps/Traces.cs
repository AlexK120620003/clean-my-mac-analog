using CleanAnalog.Core.FileSystem;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Safety;
using CleanAnalog.Core.Startup;

namespace CleanAnalog.Core.Apps;

public enum TraceKind { Folder, File, Shortcut, RegistryKey, RegistryValue, Service, ScheduledTask, FirewallRule }

public enum TraceConfidence { Low = 0, Medium = 1, High = 2 }

/// <summary>
/// One thing a program left behind: a folder, a shortcut, a registry key, a service, a
/// scheduled task or a firewall rule. Says why it matched and how sure the match is; only
/// High confidence traces that are not protected start selected.
/// </summary>
public sealed record AppTrace
{
    public required TraceKind Kind { get; init; }
    /// <summary>Path, key (HKCU\…), service name, task path or firewall rule id.</summary>
    public required string Target { get; init; }
    public required string Name { get; init; }
    public required string Reason { get; init; }
    public TraceConfidence Confidence { get; init; }
    public string? ProtectedReason { get; init; }
    public bool RequiresAdmin { get; init; }
    public long SizeBytes { get; init; }
    public string? Detail { get; init; }
    public ScanItem? Item { get; init; }
    public RegKeyRef? Key { get; init; }
    /// <summary>For <see cref="TraceKind.RegistryValue"/>: the value in <see cref="Key"/> ("" is the default value). The key itself stays.</summary>
    public string? ValueName { get; init; }
    public ServiceInfo? Service { get; init; }
    public TaskInfo? Task { get; init; }
    public FirewallRule? Rule { get; init; }
    /// <summary>Found by Install Tracker: it was created while the program was being installed.</summary>
    public bool Tracked { get; init; }

    public string Id => Kind + "|" + Target.ToLowerInvariant();
    public bool IsProtected => ProtectedReason != null;
    public bool SelectedByDefault => Confidence == TraceConfidence.High && !IsProtected;
    public bool IsFile => Kind is TraceKind.Folder or TraceKind.File or TraceKind.Shortcut;

    /// <summary>
    /// Admin-only files and folders that the removal skips: only Program Files folders go through the
    /// elevated helper. Such traces are not preselected and a dry run reports them as skipped.
    /// </summary>
    public bool SkippedForAdmin(PathEnvironment env) => IsFile && RequiresAdmin && !IsProtected
        && !(Kind == TraceKind.Folder && (PathUtil.IsStrictlyInside(Target, env.ProgramFiles) || PathUtil.IsStrictlyInside(Target, env.ProgramFilesX86)));

    public string ConfidenceLabel => Confidence switch
    {
        TraceConfidence.High => "High confidence",
        TraceConfidence.Medium => "Medium confidence",
        _ => "Low confidence",
    };

    public string KindLabel => Kind switch
    {
        TraceKind.Folder => "Folder",
        TraceKind.File => "File",
        TraceKind.Shortcut => "Shortcut",
        TraceKind.RegistryKey => "Registry key",
        TraceKind.RegistryValue => "Registry value",
        TraceKind.Service => "Service",
        TraceKind.ScheduledTask => "Scheduled task",
        _ => "Firewall rule",
    };
}

/// <summary>Where a program lives, when that can be told safely.</summary>
public static class AppFolder
{
    /// <summary>
    /// The install folder: InstallLocation, else the folder of its main program, else the folder
    /// of its uninstaller. Null when the only candidate is broad or shared (Program Files itself,
    /// Windows, a drive root, Common Files, a Package Cache).
    /// </summary>
    public static string? Of(InstalledApp app, PathEnvironment env)
    {
        foreach (var c in Candidates(app))
        {
            if (c == null || !PathUtil.IsCleanAbsolute(c)) continue;
            var f = c.TrimEnd('\\');
            if (IsSpecific(f, env)) return f;
        }
        return null;
    }

    /// <summary>
    /// The folder that shortcuts, services, tasks, file types and firewall rules point into, to tell
    /// they belong to the program. Same as <see cref="Of"/>, else its InstallLocation when that is a
    /// real folder of its own but has a name many programs share ("C:\Program Files (x86)\Steam"):
    /// such a folder is matched against, never removed. It must hold the program's own main
    /// program or uninstaller (directly, or in an "uninstall" subfolder), so a vendor folder
    /// shared by several programs ("Program Files\Google") never counts. Null for Windows, a drive
    /// root, a broad root itself (Program Files, AppData…) and shared roots (Common Files, Package Cache…).
    /// </summary>
    public static string? PointerOf(InstalledApp app, PathEnvironment env)
    {
        if (Of(app, env) is { } f) return f;
        if (app.InstallLocation is not { } raw || !PathUtil.IsCleanAbsolute(raw)) return null;
        var loc = raw.TrimEnd('\\');
        if (PathUtil.IsDriveRoot(loc) || PathUtil.IsSameOrInside(loc, env.Windows)) return null;
        if (Broad(env).Any(b => PathUtil.PathEquals(loc, b))) return null;
        foreach (var part in loc.Split('\\'))
            if (part.Equals("Common Files", StringComparison.OrdinalIgnoreCase) || part.Equals("WindowsApps", StringComparison.OrdinalIgnoreCase)
                || part.Equals("Package Cache", StringComparison.OrdinalIgnoreCase))
                return null;
        bool Own(string? file)
        {
            if (file == null || !Path.IsPathFullyQualified(file)) return false;
            var dir = Path.GetDirectoryName(file);
            if (dir != null && Path.GetFileName(dir).Equals("uninstall", StringComparison.OrdinalIgnoreCase)) dir = Path.GetDirectoryName(dir);
            return dir != null && PathUtil.PathEquals(dir, loc);
        }
        var un = CommandLine.Split(app.UninstallString ?? app.QuietUninstallString)?.FileName;
        if (un != null && CommandLine.IsMsiExec(un)) un = null;
        return Own(app.MainExecutable) || Own(un) ? loc : null;
    }

    static string[] Broad(PathEnvironment env) =>
    [
        env.ProgramFiles, env.ProgramFilesX86, env.ProgramData, env.LocalAppData, env.RoamingAppData, env.UserProfile,
        Path.Combine(env.LocalAppData, "Programs"), Path.Combine(env.UserProfile, "AppData"), env.Desktop, env.Documents, env.Downloads,
        Path.GetDirectoryName(env.UserProfile) ?? env.UserProfile,
    ];

    static IEnumerable<string?> Candidates(InstalledApp app)
    {
        yield return app.InstallLocation;
        if (app.MainExecutable is { } exe) yield return Path.GetDirectoryName(exe);
        var un = CommandLine.Split(app.UninstallString ?? app.QuietUninstallString)?.FileName;
        if (un != null && Path.IsPathFullyQualified(un) && !CommandLine.IsMsiExec(un))
        {
            var dir = Path.GetDirectoryName(un);
            // Inno Setup and NSIS keep the uninstaller in the program folder; some in a subfolder.
            if (dir != null && Path.GetFileName(dir).Equals("uninstall", StringComparison.OrdinalIgnoreCase)) dir = Path.GetDirectoryName(dir);
            yield return dir;
        }
    }

    /// <summary>True when the folder is one program's own folder, never a shared or system one.</summary>
    public static bool IsSpecific(string folder, PathEnvironment env)
    {
        if (!PathUtil.IsCleanAbsolute(folder) || PathUtil.IsDriveRoot(folder)) return false;
        if (PathUtil.IsSameOrInside(folder, env.Windows)) return false;
        var broad = Broad(env);
        if (broad.Any(b => PathUtil.PathEquals(folder, b))) return false;
        foreach (var root in broad.Take(6).Append(Path.Combine(env.LocalAppData, "Programs")).OrderByDescending(r => r.Length))
        {
            if (!PathUtil.IsStrictlyInside(folder, root)) continue;
            var top = Path.GetRelativePath(root, folder).Split('\\')[0];
            if (top.Equals("Programs", StringComparison.OrdinalIgnoreCase) && root == env.LocalAppData) continue;
            if (AppNames.IsShared(top) || top.Equals("Common Files", StringComparison.OrdinalIgnoreCase)
                || top.Equals("WindowsApps", StringComparison.OrdinalIgnoreCase) || top.Equals("Package Cache", StringComparison.OrdinalIgnoreCase))
            {
                // "Program Files\Common Files\X" or "ProgramData\Package Cache\{…}": shared roots.
                return false;
            }
            return true;
        }
        // Elsewhere ("D:\Games\X"): fine when not at the drive root's first level of shared names.
        var name = Path.GetFileName(folder);
        return !AppNames.IsShared(name);
    }
}

/// <summary>Everything a trace scan reads. Lists that could not be read stay null and are skipped.</summary>
public sealed class TraceSources
{
    public required PathEnvironment Env { get; init; }
    public required DirectorySizer Sizer { get; init; }
    public required IRegistryReader Registry { get; init; }
    public required IShortcutResolver Shortcuts { get; init; }
    public SafetyPolicy? Policy { get; init; }
    public FolderIndex? Index { get; init; }
    public IReadOnlyList<ServiceInfo>? Services { get; init; }
    public IReadOnlyList<TaskInfo>? Tasks { get; init; }
    public IReadOnlyList<FirewallRule>? FirewallRules { get; init; }
    /// <summary>Expands %VARS% in registry and service paths (the demo machine maps them to its own folders).</summary>
    public Func<string, string> Expand { get; init; } = Environment.ExpandEnvironmentVariables;
}

public sealed record TraceRequest
{
    public required InstalledApp App { get; init; }
    /// <summary>Every other installed program: their names and folders are never claimed.</summary>
    public IReadOnlyList<InstalledApp> Others { get; init; } = [];
    /// <summary>What Install Tracker saw this program create, if it was installed with tracking.</summary>
    public InstallDiff? Tracked { get; init; }
    /// <summary>Forced removal: the uninstaller did not run, so its Uninstall entry is a trace too.</summary>
    public bool Forced { get; init; }
}

/// <summary>
/// The deep scan after an uninstaller ran (or instead of it, for Forced removal): files and
/// folders, shortcuts, registry keys, services, scheduled tasks and firewall rules that still
/// belong to the program. Read-only.
/// </summary>
public sealed class TraceScanner(TraceSources src)
{
    public const string ModuleId = "uninstaller";

    sealed class Acc(TraceSources src)
    {
        public readonly List<AppTrace> List = [];
        readonly HashSet<string> _seen = new(StringComparer.OrdinalIgnoreCase);
        public bool Seen(string id) => _seen.Contains(id);
        public void Add(AppTrace t) { if (_seen.Add(t.Id)) List.Add(t); }
        public TraceSources Src => src;
    }

    public IReadOnlyList<AppTrace> Scan(TraceRequest req, CancellationToken ct = default)
    {
        var app = req.App;
        var env = src.Env;
        var folder = AppFolder.Of(app, env);
        // Its own folder may have a shared name (Steam): things pointing into it are still its own,
        // but the folder itself is never removed.
        var pointer = AppFolder.PointerOf(app, env);
        var keys = new AppKeys(folder != null && app.InstallLocation == null ? app with { InstallLocation = folder } : app);
        var others = req.Others.Where(o => o.Id != app.Id).ToList();
        var otherKeys = others.Select(o => new AppKeys(o)).ToList();
        // Folders of other programs inside this one's folder are theirs (Steam games inside Steam).
        var claimed = others.Select(o => AppFolder.Of(o, env) ?? CleanLocation(o.InstallLocation))
            .Where(f => f != null && pointer != null && PathUtil.IsStrictlyInside(f, pointer)).Select(f => f!).ToList();
        bool Into(string? cmd) => pointer != null && PathPointer.Program(cmd, src.Expand) is { } p && PathUtil.IsStrictlyInside(p, pointer)
                                  && !claimed.Any(c => PathUtil.IsSameOrInside(p, c));
        var acc = new Acc(src);

        Files(acc, app, keys, otherKeys, folder, ct);
        if (folder == null && pointer != null && Directory.Exists(pointer)) SharedInstallFolder(acc, pointer);
        Shortcuts(acc, Into, ct);
        Registry(acc, app, keys, otherKeys, pointer, Into, req.Forced, ct);
        Services(acc, keys, Into);
        Tasks(acc, Into);
        Firewall(acc, Into);
        if (req.Tracked != null) Tracked(acc, req.Tracked, ct);

        return acc.List
            .OrderBy(t => t.IsProtected)
            .ThenByDescending(t => t.Confidence)
            .ThenBy(t => t.Kind)
            .ThenByDescending(t => t.SizeBytes)
            .ToList();
    }

    // ----- files -----

    void Files(Acc acc, InstalledApp app, AppKeys keys, IReadOnlyList<AppKeys> others, string? folder, CancellationToken ct)
    {
        var index = src.Index ?? FolderIndex.Build(src.Env, ct);
        var target = folder != null ? app with { InstallLocation = folder } : app;
        var tkeys = new AppKeys(target);
        var finder = new AppLeftoverFinder(src.Env, src.Sizer, index, [.. others, tkeys]);
        foreach (var item in finder.Find(tkeys, afterUninstall: true, ct))
        {
            bool install = item.CategoryId == "install";
            var kind = item.IsDirectory ? TraceKind.Folder : item.Path.EndsWith(".lnk", StringComparison.OrdinalIgnoreCase) ? TraceKind.Shortcut : TraceKind.File;
            var high = item.Tag == "high";
            acc.Add(new AppTrace
            {
                Kind = kind,
                Target = item.Path,
                Name = item.DisplayName,
                Reason = StripConfidence(item.Reason),
                Confidence = high ? TraceConfidence.High : TraceConfidence.Low,
                ProtectedReason = FileProtection(item, install ? folder : null),
                RequiresAdmin = item.RequiresAdmin,
                SizeBytes = item.SizeBytes,
                Detail = item.Detail,
                Item = item with { SelectedByDefault = high },
            });
        }
    }

    static string? CleanLocation(string? loc) => loc != null && PathUtil.IsCleanAbsolute(loc) && !PathUtil.IsDriveRoot(loc) ? loc.TrimEnd('\\') : null;

    /// <summary>
    /// An install folder with a name many programs share (Steam keeps its games inside): listed so
    /// the user sees it, but protected, so it is never removed.
    /// </summary>
    void SharedInstallFolder(Acc acc, string folder)
    {
        var name = Path.GetFileName(folder);
        acc.Add(new AppTrace
        {
            Kind = TraceKind.Folder,
            Target = folder,
            Name = name,
            Reason = L.T("Its install folder"),
            Confidence = TraceConfidence.High,
            ProtectedReason = L.F("\u201C{0}\u201D is a shared folder name; other programs (games, for example) may keep files in it", name),
            RequiresAdmin = PathUtil.IsStrictlyInside(folder, src.Env.ProgramFiles) || PathUtil.IsStrictlyInside(folder, src.Env.ProgramFilesX86),
            Detail = src.Env.Pretty(folder),
        });
    }

    static string StripConfidence(string reason) => AppLeftoverFinder.StripConfidence(reason);

    /// <summary>A shown text in the UI language; null stays null (the English source is kept for checks elsewhere).</summary>
    static string? Tr(string? english) => english == null ? null : L.T(english);

    string? FileProtection(ScanItem item, string? programFolder)
    {
        if (src.Policy == null) return null;
        var scope = TraceFiles.ScopeFor([item], src.Env, programFolder);
        var d = src.Policy.Check(item.Path, scope);
        return d.Allowed ? null : Tr(d.Reason) ?? L.T("Protected location");
    }

    void Shortcuts(Acc acc, Func<string?, bool> into, CancellationToken ct)
    {
        var env = src.Env;
        var publicDesktop = Path.Combine(Path.GetDirectoryName(env.UserProfile) ?? env.UserProfile, "Public", "Desktop");
        var places = new (string Dir, int Depth, bool Admin, string Where)[]
        {
            (env.Desktop, 0, false, "A shortcut on your desktop that opens a file in its install folder"),
            (publicDesktop, 0, true, "A shortcut on the desktop of all users that opens a file in its install folder"),
            (FolderIndex.StartMenu(env), 2, false, "A shortcut in the Start menu that opens a file in its install folder"),
            (FolderIndex.CommonStartMenu(env), 2, true, "A shortcut in the Start menu of all users that opens a file in its install folder"),
        };
        foreach (var (dir, depth, admin, where) in places)
        {
            ct.ThrowIfCancellationRequested();
            if (!Directory.Exists(dir)) continue;
            List<string> links;
            try
            {
                links = Directory.EnumerateFiles(dir, "*.lnk", new EnumerationOptions
                {
                    RecurseSubdirectories = depth > 0, MaxRecursionDepth = depth, IgnoreInaccessible = true, AttributesToSkip = FileAttributes.ReparsePoint,
                }).ToList();
            }
            catch { continue; }
            foreach (var lnk in links)
            {
                if (acc.Seen(TraceKind.Shortcut + "|" + lnk.ToLowerInvariant())) continue;
                var info = src.Shortcuts.Resolve(lnk);
                if (!into(info?.Target)) continue;
                var item = new ScanItem
                {
                    Path = lnk,
                    Name = Path.GetFileNameWithoutExtension(lnk),
                    SizeBytes = SafeLength(lnk),
                    ModuleId = ModuleId,
                    CategoryId = PathUtil.IsSameOrInside(lnk, env.Desktop) ? "desktop" : "startmenu",
                    Risk = Risk.Review,
                    SelectedByDefault = !admin,
                    RequiresAdmin = admin,
                    Reason = L.T("A shortcut to a file in its install folder"),
                    Tag = "high",
                    Detail = env.Pretty(lnk),
                }.Normalized();
                acc.Add(new AppTrace
                {
                    Kind = TraceKind.Shortcut,
                    Target = lnk,
                    Name = item.Name,
                    Reason = L.T(where),
                    Confidence = TraceConfidence.High,
                    ProtectedReason = admin ? null : FileProtection(item, null),
                    RequiresAdmin = admin,
                    SizeBytes = item.SizeBytes,
                    Detail = env.Pretty(lnk),
                    Item = item,
                });
            }
        }
    }

    static long SafeLength(string p) { try { return new FileInfo(p).Length; } catch { return 0; } }

    // ----- registry -----

    static readonly (RegHive Hive, string Path, RegView View)[] SoftwareRoots =
    [
        (RegHive.CurrentUser, "Software", RegView.Default),
        (RegHive.LocalMachine, "SOFTWARE", RegView.Registry64),
        (RegHive.LocalMachine, "SOFTWARE", RegView.Registry32),
    ];

    /// <summary>"HKCU\Software\Microsoft\Windows\CurrentVersion\Run › Tray".</summary>
    public static string ValueTarget(RegKeyRef key, string name) => key.Display + " › " + (name.Length == 0 ? "(Default)" : name);

    /// <summary>Adds a key trace. <paramref name="reason"/> is the English text (a format when <paramref name="arg"/> is set).</summary>
    void AddKey(Acc acc, RegKeyRef key, TraceConfidence conf, string reason, bool tracked = false, string? arg = null)
    {
        if (acc.Seen(TraceKind.RegistryKey + "|" + key.Display.ToLowerInvariant())) return;
        if (src.Registry.Values(key.Hive, key.Path, key.View) == null) return;
        // A key below one already listed goes with it.
        if (acc.List.Any(t => t.Kind == TraceKind.RegistryKey && t.Key != null && t.Key.Contains(key))) return;
        acc.Add(new AppTrace
        {
            Kind = TraceKind.RegistryKey,
            Target = key.Display,
            Name = key.Name,
            Reason = arg == null ? L.T(reason) : L.F(reason, arg),
            Confidence = conf,
            ProtectedReason = Tr(RegistryProtection.Check(key)),
            RequiresAdmin = key.Hive == RegHive.LocalMachine,
            Detail = key.Display,
            Key = key,
            Tracked = tracked,
        });
    }

    void Registry(Acc acc, InstalledApp app, AppKeys keys, IReadOnlyList<AppKeys> others, string? folder, Func<string?, bool> into, bool forced, CancellationToken ct)
    {
        var reg = src.Registry;

        // Its own Uninstall entry, if it is still there.
        if (app.Hive is { } h && app.KeyName != null)
        {
            var path = (h == RegHive.CurrentUser ? @"Software\Microsoft\Windows\CurrentVersion\Uninstall" : UninstallEntryParser.UninstallPath) + "\\" + app.KeyName;
            AddKey(acc, RegKeyRef.Of(h, path, app.View ?? RegView.Default), TraceConfidence.High,
                forced ? "Its entry in Installed apps, removed without running the uninstaller" : "Its entry in Installed apps, still there after the uninstaller ran");
        }

        bool sharedVendor = keys.Vendor != null && others.Any(o => o.Vendor == keys.Vendor);
        foreach (var (hive, root, view) in SoftwareRoots)
        {
            ct.ThrowIfCancellationRequested();
            foreach (var name in reg.SubKeyNames(hive, root, view) ?? [])
            {
                var key = RegKeyRef.Of(hive, root + "\\" + name, view);
                // Nothing below Microsoft, Classes, Policies… is ever a program's settings key here.
                if (RegistryProtection.Check(hive, key.CanonicalPath + "\\x") != null) continue;
                var m = keys.Match(name);
                if (m == NameMatch.None) continue;
                var best = others.Select(o => o.Match(name)).DefaultIfEmpty(NameMatch.None).Max();
                switch (m)
                {
                    case NameMatch.Exact when best < NameMatch.Token:
                        AddKey(acc, key, TraceConfidence.High, "Settings key named exactly like the program");
                        break;
                    case NameMatch.Exact or NameMatch.Token when best < m:
                        AddKey(acc, key, TraceConfidence.Low, "Settings key that shares one word of its name");
                        break;
                    case NameMatch.Vendor:
                    {
                        var children = reg.SubKeyNames(hive, key.Path, view) ?? [];
                        bool allOurs = true;
                        foreach (var child in children)
                        {
                            var cm = keys.Match(child);
                            var cbest = others.Select(o => o.Match(child)).DefaultIfEmpty(NameMatch.None).Max();
                            if (cm == NameMatch.Exact && cbest < NameMatch.Token) AddKey(acc, key.Child(child), TraceConfidence.High, "Its key inside the publisher's key");
                            else if (cm >= NameMatch.Token && cbest < cm) AddKey(acc, key.Child(child), TraceConfidence.Low, "A key inside the publisher's key that shares a word of its name");
                            else allOurs = false;
                        }
                        if (!sharedVendor && best < NameMatch.Vendor)
                            AddKey(acc, key, allOurs ? TraceConfidence.Medium : TraceConfidence.Low,
                                allOurs ? "The publisher's key; no other installed program uses it" : "The publisher's key; it holds other keys too");
                        break;
                    }
                }
            }
        }

        if (folder == null) return;

        // Other Uninstall entries into its folder whose uninstaller is gone (a second, per-user registration).
        foreach (var (hive, view, path) in new[]
        {
            (RegHive.LocalMachine, RegView.Registry64, UninstallEntryParser.UninstallPath),
            (RegHive.LocalMachine, RegView.Registry32, UninstallEntryParser.UninstallPath),
            (RegHive.CurrentUser, RegView.Default, @"Software\Microsoft\Windows\CurrentVersion\Uninstall"),
        })
        {
            foreach (var name in reg.SubKeyNames(hive, path, view) ?? [])
            {
                if (name.Equals(app.KeyName, StringComparison.OrdinalIgnoreCase) && hive == app.Hive) continue;
                var v = reg.Values(hive, path + "\\" + name, view);
                if (v == null) continue;
                var loc = UninstallEntryParser.CleanFolder(v.Str("InstallLocation"));
                var un = PathPointer.Program(v.Str("UninstallString"), src.Expand);
                bool points = (loc != null && PathUtil.IsSameOrInside(loc, folder)) || (un != null && PathUtil.IsStrictlyInside(un, folder));
                if (!points || (un != null && FileProbe.Exists(un) != false)) continue;
                AddKey(acc, RegKeyRef.Of(hive, path + "\\" + name, view), TraceConfidence.Medium,
                    "Another entry in Installed apps for its folder; its uninstaller is gone");
            }
        }

        // App Paths: lets Run (Win+R) start its program.
        foreach (var (hive, root, view) in SoftwareRoots)
        {
            var ap = (hive == RegHive.CurrentUser ? "Software" : "SOFTWARE") + @"\Microsoft\Windows\CurrentVersion\App Paths";
            foreach (var name in reg.SubKeyNames(hive, ap, view) ?? [])
            {
                var v = reg.Values(hive, ap + "\\" + name, view);
                if (v == null) continue;
                if (into(v.Str("")) || (v.Str("Path") is { } p && UninstallEntryParser.CleanFolder(p) is { } pf && PathUtil.IsSameOrInside(pf, folder)))
                    AddKey(acc, RegKeyRef.Of(hive, ap + "\\" + name, view), TraceConfidence.High, "Its App Paths entry (starts it from Run)");
            }
        }

        Classes(acc, into, ct);
    }

    static readonly string[] MenuRoots = ["*", "AllFilesystemObjects", "Directory", @"Directory\Background", "Folder", "Drive", "DesktopBackground", "lnkfile", "exefile"];

    void Classes(Acc acc, Func<string?, bool> into, CancellationToken ct)
    {
        var reg = src.Registry;
        var roots = new (RegHive Hive, string Path, RegView View)[]
        {
            (RegHive.CurrentUser, @"Software\Classes", RegView.Default),
            (RegHive.LocalMachine, @"SOFTWARE\Classes", RegView.Registry64),
            (RegHive.LocalMachine, @"SOFTWARE\Classes", RegView.Registry32),
        };
        string? Default(RegHive h, string p, RegView v) => reg.Values(h, p, v)?.Str("");

        foreach (var (hive, root, view) in roots)
        {
            ct.ThrowIfCancellationRequested();
            // COM classes served from its folder (shell extensions included).
            var ours = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var clsid in reg.SubKeyNames(hive, root + @"\CLSID", view) ?? [])
            {
                ct.ThrowIfCancellationRequested();
                var p = root + @"\CLSID\" + clsid;
                if (into(Default(hive, p + @"\InprocServer32", view)) || into(Default(hive, p + @"\LocalServer32", view)))
                {
                    ours.Add(clsid);
                    AddKey(acc, RegKeyRef.Of(hive, p, view), TraceConfidence.High, "A COM class (for example a shell extension) served from its folder");
                }
            }

            foreach (var name in reg.SubKeyNames(hive, root, view) ?? [])
            {
                ct.ThrowIfCancellationRequested();
                if (name.StartsWith('.') || name.Equals("CLSID", StringComparison.OrdinalIgnoreCase)) continue;
                var p = root + "\\" + name;
                if (name.Equals("Applications", StringComparison.OrdinalIgnoreCase))
                {
                    foreach (var exe in reg.SubKeyNames(hive, p, view) ?? [])
                        if (into(Default(hive, p + "\\" + exe + @"\shell\open\command", view)))
                            AddKey(acc, RegKeyRef.Of(hive, p + "\\" + exe, view), TraceConfidence.High, "Its program registration for Open with");
                    continue;
                }
                if (MenuRoots.Any(r => r.Equals(name, StringComparison.OrdinalIgnoreCase)))
                {
                    foreach (var sub in new[] { name, name + @"\Background" })
                    {
                        var sp = root + "\\" + sub;
                        foreach (var verb in reg.SubKeyNames(hive, sp + @"\shell", view) ?? [])
                            if (into(Default(hive, sp + @"\shell\" + verb + @"\command", view)))
                                AddKey(acc, RegKeyRef.Of(hive, sp + @"\shell\" + verb, view), TraceConfidence.High, "A right-click menu command ({0}) that runs a file in its folder", arg: name);
                        foreach (var kind in new[] { "ContextMenuHandlers", "DragDropHandlers" })
                            foreach (var h in reg.SubKeyNames(hive, sp + @"\shellex\" + kind, view) ?? [])
                            {
                                var id = CommandLine.IsGuid(h) ? h : Default(hive, sp + @"\shellex\" + kind + "\\" + h, view);
                                if (id != null && ours.Contains(id.Trim()))
                                    AddKey(acc, RegKeyRef.Of(hive, sp + @"\shellex\" + kind + "\\" + h, view), TraceConfidence.High, "A right-click menu handler ({0}) from its folder", arg: name);
                            }
                    }
                    continue;
                }
                // A file type or link protocol (ProgID) that opens with its program.
                if (into(Default(hive, p + @"\shell\open\command", view)))
                    AddKey(acc, RegKeyRef.Of(hive, p, view), TraceConfidence.High, "A file type or link that opens with its program");
                else if (into(CommandLine.SplitIcon(Default(hive, p + @"\DefaultIcon", view) ?? "").Path))
                    AddKey(acc, RegKeyRef.Of(hive, p, view), TraceConfidence.Medium, "A file type whose icon comes from its folder");
            }
        }
    }

    // ----- services, tasks, firewall -----

    void Services(Acc acc, AppKeys keys, Func<string?, bool> into)
    {
        foreach (var s in src.Services ?? [])
        {
            bool points = into(s.PathName);
            bool named = !points && keys.Match(s.Name) == NameMatch.Exact && PathPointer.Program(s.PathName, src.Expand) is { } exe && FileProbe.Exists(exe) == false;
            if (!points && !named) continue;
            var exeName = Path.GetFileName(PathPointer.Program(s.PathName, src.Expand) ?? s.Name);
            acc.Add(new AppTrace
            {
                Kind = TraceKind.Service,
                Target = s.Name,
                Name = string.IsNullOrWhiteSpace(s.DisplayName) ? s.Name : s.DisplayName,
                Reason = points ? L.F("A service that runs {0} from its folder", exeName) : L.T("A service named like the program whose program file is gone"),
                Confidence = points ? TraceConfidence.High : TraceConfidence.Medium,
                ProtectedReason = Tr(ProtectedService(s)),
                RequiresAdmin = true,
                Detail = s.Name + " · " + s.PathName,
                Service = s,
            });
        }
    }

    static readonly HashSet<string> CriticalServices = new(StringComparer.OrdinalIgnoreCase)
    {
        "wuauserv", "WinDefend", "mpssvc", "BFE", "EventLog", "RpcSs", "Dhcp", "Dnscache", "LanmanWorkstation", "LanmanServer", "Winmgmt",
        "Spooler", "WSearch", "TrustedInstaller", "msiserver", "BITS", "CryptSvc", "AudioSrv", "Audiosrv", "Schedule", "SamSs", "PlugPlay",
    };

    string? ProtectedService(ServiceInfo s)
    {
        if (CriticalServices.Contains(s.Name)) return "A Windows service";
        var exe = PathPointer.Program(s.PathName, src.Expand);
        if (exe != null && PathUtil.IsSameOrInside(exe, src.Env.Windows)) return "Runs from the Windows folder";
        return null;
    }

    void Tasks(Acc acc, Func<string?, bool> into)
    {
        foreach (var t in src.Tasks ?? [])
        {
            if (!into(t.Command)) continue;
            acc.Add(new AppTrace
            {
                Kind = TraceKind.ScheduledTask,
                Target = t.Path,
                Name = t.Path.TrimStart('\\'),
                Reason = L.F("A scheduled task that runs {0} from its folder", Path.GetFileName(PathPointer.Program(t.Command, src.Expand))),
                Confidence = TraceConfidence.High,
                ProtectedReason = t.Path.StartsWith(@"\Microsoft\", StringComparison.OrdinalIgnoreCase) ? L.T("A Windows task") : null,
                RequiresAdmin = true,
                Detail = t.Path + " · " + t.Command,
                Task = t,
            });
        }
    }

    void Firewall(Acc acc, Func<string?, bool> into)
    {
        foreach (var r in src.FirewallRules ?? [])
        {
            if (!into(r.Program)) continue;
            acc.Add(new AppTrace
            {
                Kind = TraceKind.FirewallRule,
                Target = r.Id,
                Name = r.Name,
                Reason = L.F("A firewall rule ({0}, {1}) for {2}", L.T(r.Direction.ToLowerInvariant() + "bound"), L.T(r.Action.ToLowerInvariant()), Path.GetFileName(r.Program)),
                Confidence = TraceConfidence.High,
                ProtectedReason = r.IsSystem ? L.T("A Windows rule") : null,
                RequiresAdmin = true,
                Detail = r.Program,
                Rule = r,
            });
        }
    }

    // ----- Install Tracker -----

    void Tracked(Acc acc, InstallDiff diff, CancellationToken ct)
    {
        var env = src.Env;
        foreach (var p in diff.AddedPaths)
        {
            ct.ThrowIfCancellationRequested();
            bool dir = Directory.Exists(p);
            if (!dir && !File.Exists(p)) continue;
            if (acc.List.Any(t => t.IsFile && PathUtil.IsSameOrInside(p, t.Target))) continue;
            var size = dir ? src.Sizer.Measure(p, ct).Bytes : SafeLength(p);
            var admin = PathUtil.IsStrictlyInside(p, env.ProgramFiles) || PathUtil.IsStrictlyInside(p, env.ProgramFilesX86)
                        || PathUtil.IsStrictlyInside(p, FolderIndex.CommonStartMenu(env));
            var item = new ScanItem
            {
                Path = p, IsDirectory = dir, SizeBytes = size, ModuleId = ModuleId, CategoryId = "tracked", Risk = Risk.Review,
                SelectedByDefault = true, RequiresAdmin = admin, Reason = L.T("Created while it was installed"), Tag = "high", Detail = env.Pretty(p),
            }.Normalized();
            var programFolder = admin && dir ? p : null;
            acc.Add(new AppTrace
            {
                Kind = dir ? TraceKind.Folder : p.EndsWith(".lnk", StringComparison.OrdinalIgnoreCase) ? TraceKind.Shortcut : TraceKind.File,
                Target = p,
                Name = item.DisplayName,
                Reason = L.T("Created while it was installed (Install Tracker)"),
                Confidence = TraceConfidence.High,
                ProtectedReason = programFolder != null && !AppFolder.IsSpecific(p, env) ? L.T("A shared folder") : FileProtection(item, programFolder),
                RequiresAdmin = admin,
                SizeBytes = size,
                Detail = env.Pretty(p),
                Item = item,
                Tracked = true,
            });
        }
        foreach (var k in diff.AddedKeys)
            if (RegKeyRef.Parse(k) is { } key) AddKey(acc, key, TraceConfidence.High, "Created while it was installed (Install Tracker)", tracked: true);
        foreach (var v in diff.AddedValues)
        {
            ct.ThrowIfCancellationRequested();
            if (RegKeyRef.Parse(v.Key) is not { } key) continue;
            // A value inside a key that is removed as a whole goes with it.
            if (acc.List.Any(t => t.Kind == TraceKind.RegistryKey && t.Key != null && t.Key.Contains(key))) continue;
            var values = src.Registry.Values(key.Hive, key.Path, key.View);
            if (values == null || !values.ContainsKey(v.Name)) continue;
            var id = TraceKind.RegistryValue + "|" + ValueTarget(key, v.Name).ToLowerInvariant();
            if (acc.Seen(id)) continue;
            acc.Add(new AppTrace
            {
                Kind = TraceKind.RegistryValue,
                Target = ValueTarget(key, v.Name),
                Name = v.Name.Length == 0 ? L.F("(Default) in {0}", key.Name) : v.Name,
                Reason = L.T(v.Certain ? "Added to an existing key while it was installed (Install Tracker); only this value is removed"
                    : "Written to an existing key while it was installed; Windows did not say whether it was there before"),
                Confidence = v.Certain ? TraceConfidence.High : TraceConfidence.Low,
                ProtectedReason = Tr(RegistryValueProtection.Check(key, v.Name)),
                RequiresAdmin = key.Hive == RegHive.LocalMachine,
                Detail = L.F("{0} · value {1}", key.Display, v.Name.Length == 0 ? L.T("(Default)") : v.Name),
                Key = key,
                ValueName = v.Name,
                Tracked = true,
            });
        }
        foreach (var s in src.Services ?? [])
            if (diff.AddedServices.Contains(s.Name, StringComparer.OrdinalIgnoreCase) && !acc.Seen(TraceKind.Service + "|" + s.Name.ToLowerInvariant()))
                acc.Add(new AppTrace
                {
                    Kind = TraceKind.Service, Target = s.Name, Name = s.DisplayName, Reason = L.T("Created while it was installed (Install Tracker)"),
                    Confidence = TraceConfidence.High, ProtectedReason = Tr(ProtectedService(s)), RequiresAdmin = true, Detail = s.Name + " · " + s.PathName, Service = s, Tracked = true,
                });
        foreach (var t in src.Tasks ?? [])
            if (diff.AddedTasks.Contains(t.Path, StringComparer.OrdinalIgnoreCase) && !acc.Seen(TraceKind.ScheduledTask + "|" + t.Path.ToLowerInvariant()))
                acc.Add(new AppTrace
                {
                    Kind = TraceKind.ScheduledTask, Target = t.Path, Name = t.Path.TrimStart('\\'), Reason = L.T("Created while it was installed (Install Tracker)"),
                    Confidence = TraceConfidence.High, ProtectedReason = t.Path.StartsWith(@"\Microsoft\", StringComparison.OrdinalIgnoreCase) ? L.T("A Windows task") : null,
                    RequiresAdmin = true, Detail = t.Path + " · " + t.Command, Task = t, Tracked = true,
                });
        foreach (var r in src.FirewallRules ?? [])
            if (diff.AddedFirewallRules.Contains(r.Id, StringComparer.OrdinalIgnoreCase) && !acc.Seen(TraceKind.FirewallRule + "|" + r.Id.ToLowerInvariant()))
                acc.Add(new AppTrace
                {
                    Kind = TraceKind.FirewallRule, Target = r.Id, Name = r.Name, Reason = L.T("Created while it was installed (Install Tracker)"),
                    Confidence = TraceConfidence.High, ProtectedReason = r.IsSystem ? L.T("A Windows rule") : null, RequiresAdmin = true, Detail = r.Program, Rule = r, Tracked = true,
                });
    }
}

/// <summary>Removal scopes for file traces.</summary>
public static class TraceFiles
{
    /// <summary>
    /// AppData, ProgramData and Start menu traces use the leftover scope; desktop shortcuts are
    /// personal files, so they get a user-data scope (Recycle Bin only); the install folder is an
    /// allowed program folder.
    /// </summary>
    public static RemovalScope ScopeFor(IReadOnlyList<ScanItem> items, PathEnvironment env, string? programFolder)
    {
        var desk = items.Where(i => IsDesktopShortcut(i, env)).ToList();
        var rest = items.Except(desk).ToList();
        var scope = LeftoverScope.For(rest, env, programFolder);
        if (desk.Count > 0) scope = scope with { AllowsUserData = true };
        return scope;
    }

    public static bool IsDesktopShortcut(ScanItem i, PathEnvironment env) =>
        !i.IsDirectory && i.Path.EndsWith(".lnk", StringComparison.OrdinalIgnoreCase) && PathUtil.IsStrictlyInside(i.Path, env.Desktop)
        && PathUtil.PathEquals(Path.GetDirectoryName(i.Path)!, env.Desktop);
}
