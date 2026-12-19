using CleanAnalog.Core.FileSystem;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Safety;

namespace CleanAnalog.Core.Apps;

/// <summary>A place where programs keep data (spec 14.2, Windows column).</summary>
public sealed record LeftoverRoot(string Id, string Title, string Path, bool RequiresAdmin, bool ShortcutsOnly = false);

/// <summary>One direct child of a <see cref="LeftoverRoot"/>.</summary>
public sealed record FolderEntry(LeftoverRoot Root, string Path, string Name, bool IsDirectory, DateTime LastWriteUtc);

/// <summary>Direct children of the leftover roots, listed once per scan and shared by all apps.</summary>
public sealed class FolderIndex
{
    public IReadOnlyList<FolderEntry> Entries { get; }
    public IReadOnlyList<string> Inaccessible { get; }

    FolderIndex(IReadOnlyList<FolderEntry> e, IReadOnlyList<string> i) { Entries = e; Inaccessible = i; }

    public static IReadOnlyList<LeftoverRoot> Roots(PathEnvironment env) =>
    [
        new("roaming", "AppData (Roaming)", env.RoamingAppData, false),
        new("local", "AppData (Local)", env.LocalAppData, false),
        new("locallow", "AppData (LocalLow)", Path.Combine(env.UserProfile, "AppData", "LocalLow"), false),
        new("programs", "Programs", Path.Combine(env.LocalAppData, "Programs"), false),
        new("packages", "Store app data", Path.Combine(env.LocalAppData, "Packages"), false),
        new("programdata", "ProgramData", env.ProgramData, false),
        new("startmenu", "Start menu", StartMenu(env), false, ShortcutsOnly: true),
        new("startmenu-all", "Start menu (all users)", CommonStartMenu(env), true, ShortcutsOnly: true),
    ];

    public static string StartMenu(PathEnvironment env) => Path.Combine(env.RoamingAppData, "Microsoft", "Windows", "Start Menu", "Programs");
    public static string CommonStartMenu(PathEnvironment env) => Path.Combine(env.ProgramData, "Microsoft", "Windows", "Start Menu", "Programs");

    public static FolderIndex Build(PathEnvironment env, CancellationToken ct = default)
    {
        var entries = new List<FolderEntry>();
        var bad = new List<string>();
        foreach (var root in Roots(env))
        {
            ct.ThrowIfCancellationRequested();
            if (!Directory.Exists(root.Path)) continue;
            try
            {
                foreach (var info in new DirectoryInfo(root.Path).EnumerateFileSystemInfos())
                {
                    if ((info.Attributes & FileAttributes.ReparsePoint) != 0) continue;
                    bool dir = (info.Attributes & FileAttributes.Directory) != 0;
                    if (!dir && !root.ShortcutsOnly) continue;
                    if (!dir && !info.Name.EndsWith(".lnk", StringComparison.OrdinalIgnoreCase)) continue;
                    // The two top Start menu folders hold other programs' shortcuts; Startup is Startup Items' ground.
                    if (root.ShortcutsOnly && dir && (info.Name.Equals("Startup", StringComparison.OrdinalIgnoreCase)
                        || info.Name.Equals("Administrative Tools", StringComparison.OrdinalIgnoreCase)
                        || info.Name.Equals("Accessories", StringComparison.OrdinalIgnoreCase)
                        || info.Name.Equals("Maintenance", StringComparison.OrdinalIgnoreCase)
                        || info.Name.Equals("System Tools", StringComparison.OrdinalIgnoreCase)
                        || info.Name.Equals("Accessibility", StringComparison.OrdinalIgnoreCase))) continue;
                    entries.Add(new FolderEntry(root, info.FullName, info.Name, dir, info.LastWriteTimeUtc));
                }
            }
            catch (UnauthorizedAccessException) { bad.Add(root.Path); }
            catch (IOException) { bad.Add(root.Path); }
        }
        return new FolderIndex(entries, bad);
    }

    /// <summary>Children of one folder (vendor folders like %APPDATA%\JetBrains).</summary>
    public static IReadOnlyList<FolderEntry> Children(FolderEntry parent)
    {
        try
        {
            return new DirectoryInfo(parent.Path).EnumerateDirectories()
                .Where(d => (d.Attributes & FileAttributes.ReparsePoint) == 0)
                .Select(d => new FolderEntry(parent.Root, d.FullName, d.Name, true, d.LastWriteTimeUtc)).ToList();
        }
        catch { return []; }
    }
}

/// <summary>
/// Which leftover paths may be removed, and the removal scope for them. A folder is allowed only
/// as an exact, reviewed path one or two levels under a leftover root, never a shared folder.
/// </summary>
public static class LeftoverScope
{
    public static bool IsAllowedTarget(string path, PathEnvironment env)
    {
        if (!PathUtil.IsCleanAbsolute(path)) return false;
        var name = Path.GetFileName(path.TrimEnd('\\'));
        if (string.IsNullOrEmpty(name)) return false;
        // Most specific root first: the Start menu lives inside Roaming, Programs inside Local.
        foreach (var root in FolderIndex.Roots(env).Where(r => !r.RequiresAdmin).OrderByDescending(r => r.Path.Length))
        {
            if (!PathUtil.IsStrictlyInside(path, root.Path)) continue;
            var rel = Path.GetRelativePath(root.Path, path).Split('\\');
            if (rel.Length > 2) return false;
            var top = rel[0];
            if (root.Id != "startmenu" && root.Id != "packages" && AppNames.IsShared(top)) return false;
            if (root.Id == "packages" && !AppNames.LooksLikePackageFamily(top)) return false;
            // %LOCALAPPDATA%\Programs and \Packages are their own roots; never as "AppData (Local)" children.
            if (root.Id == "local" && (top.Equals("Programs", StringComparison.OrdinalIgnoreCase) || top.Equals("Packages", StringComparison.OrdinalIgnoreCase))) return false;
            return true;
        }
        return false;
    }

    /// <summary>
    /// Folders become exact allowed paths (the folder itself may go); shortcuts are allowed inside
    /// their Start menu folder. Anything that fails <see cref="IsAllowedTarget"/> gets no scope, so
    /// the policy refuses it.
    /// </summary>
    public static RemovalScope For(IEnumerable<ScanItem> items, PathEnvironment env, string? programFolder = null)
    {
        var exact = new List<string>();
        var roots = new List<string>();
        foreach (var i in items)
        {
            if (programFolder != null && PathUtil.PathEquals(i.Path, programFolder)) { exact.Add(i.Path); continue; }
            if (!IsAllowedTarget(i.Path, env)) continue;
            if (i.IsDirectory) exact.Add(i.Path);
            else if (Path.GetDirectoryName(i.Path) is { } parent) roots.Add(parent);
        }
        return new RemovalScope
        {
            AllowedProgramFolders = exact.Distinct(StringComparer.OrdinalIgnoreCase).ToList(),
            AllowedRoots = roots.Distinct(StringComparer.OrdinalIgnoreCase).ToList(),
        };
    }
}

/// <summary>Finds what one installed program keeps outside its install folder (Uninstaller detail pane).</summary>
public sealed class AppLeftoverFinder
{
    readonly PathEnvironment _env;
    readonly DirectorySizer _sizer;
    readonly FolderIndex _index;
    readonly IReadOnlyList<AppKeys> _all;

    public const string ModuleId = "uninstaller";

    public AppLeftoverFinder(PathEnvironment env, DirectorySizer sizer, FolderIndex index, IReadOnlyList<AppKeys> allApps)
    {
        _env = env; _sizer = sizer; _index = index; _all = allApps;
    }

    /// <summary>
    /// High confidence (pre-selected): named exactly like the program, its install folder, its
    /// executable or its package, and no other program claims it. Low (never pre-selected): one
    /// word of the name, or the publisher's folder when no other installed program shares it.
    /// </summary>
    public IReadOnlyList<ScanItem> Find(AppKeys app, bool afterUninstall, CancellationToken ct = default)
    {
        var found = new List<ScanItem>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var others = _all.Where(a => a.App.Id != app.App.Id).ToList();
        bool sharedVendor = app.Vendor != null && others.Any(o => o.Vendor == app.Vendor);

        void Add(FolderEntry e, bool high, string reason)
        {
            if (!seen.Add(e.Path)) return;
            if (!LeftoverScope.IsAllowedTarget(e.Path, _env) && !e.Root.RequiresAdmin) return;
            ct.ThrowIfCancellationRequested();
            var size = _sizer.Measure(e.Path, ct);
            found.Add(new ScanItem
            {
                Path = e.Path,
                Name = e.IsDirectory ? e.Name : Path.GetFileNameWithoutExtension(e.Name),
                IsDirectory = e.IsDirectory,
                SizeBytes = size.Bytes,
                ModuleId = ModuleId,
                CategoryId = e.Root.Id,
                Risk = high ? Risk.Review : Risk.Caution,
                SelectedByDefault = high && !e.Root.RequiresAdmin,
                Reason = Confidence(high, reason),
                LastUsed = size.NewestWriteUtc > DateTime.MinValue ? new DateTimeOffset(size.NewestWriteUtc, TimeSpan.Zero) : new DateTimeOffset(e.LastWriteUtc, TimeSpan.Zero),
                RequiresAdmin = e.Root.RequiresAdmin,
                Tag = high ? "high" : "low",
                Detail = _env.Pretty(e.Path),
            }.Normalized());
        }

        // The install folder itself, once the uninstaller has run and left it behind.
        if (afterUninstall && app.App.InstallLocation is { } loc && Directory.Exists(loc) && !PathUtil.IsDriveRoot(loc)
            && !AppNames.IsShared(Path.GetFileName(loc.TrimEnd('\\'))))
        {
            var inProgramFiles = PathUtil.IsStrictlyInside(loc, _env.ProgramFiles) || PathUtil.IsStrictlyInside(loc, _env.ProgramFilesX86);
            var root = new LeftoverRoot("install", "Install folder", Path.GetDirectoryName(loc) ?? loc, inProgramFiles);
            var size = _sizer.Measure(loc, ct);
            seen.Add(loc);
            found.Add(new ScanItem
            {
                Path = loc,
                Name = Path.GetFileName(loc),
                IsDirectory = true,
                SizeBytes = size.Bytes,
                ModuleId = ModuleId,
                CategoryId = root.Id,
                Risk = Risk.Review,
                SelectedByDefault = !inProgramFiles,
                Reason = Confidence(true, "its install folder, left after the uninstaller ran"),
                RequiresAdmin = inProgramFiles,
                Tag = "high",
                Detail = _env.Pretty(loc),
            }.Normalized());
        }

        foreach (var e in _index.Entries)
        {
            ct.ThrowIfCancellationRequested();
            // Store app data: the package folder is the app's own.
            if (e.Root.Id == "packages")
            {
                if (app.App.PackageFamilyName is { } pfn && e.Name.Equals(pfn, StringComparison.OrdinalIgnoreCase))
                    Add(e, true, "the Store app's own data folder");
                continue;
            }
            // Before uninstalling, the program's own folder under Programs is the program, not data.
            if (!afterUninstall && app.LivesIn(e.Path)) continue;

            var matchName = e.IsDirectory ? e.Name : Path.GetFileNameWithoutExtension(e.Name);
            var m = app.Match(matchName);
            if (m == NameMatch.None) continue;
            var best = others.Select(o => o.Match(matchName)).DefaultIfEmpty(NameMatch.None).Max();
            var claimedByOther = others.Any(o => o.LivesIn(e.Path));
            if (claimedByOther) continue;

            switch (m)
            {
                case NameMatch.Exact when best < NameMatch.Token:
                    Add(e, true, e.IsDirectory ? "named exactly like the program" : "a shortcut named like the program");
                    break;
                case NameMatch.Exact or NameMatch.Token when best < m:
                    Add(e, false, "one word of its name matches");
                    break;
                case NameMatch.Vendor:
                    if (!e.IsDirectory) break;
                    // Look inside the publisher's folder for the program's own folder.
                    foreach (var child in FolderIndex.Children(e))
                    {
                        var cm = app.Match(child.Name);
                        if (cm == NameMatch.None) continue;
                        var cbest = others.Select(o => o.Match(child.Name)).DefaultIfEmpty(NameMatch.None).Max();
                        if (cm == NameMatch.Exact && cbest < NameMatch.Token) Add(child, true, "its folder inside the publisher's folder");
                        else if (cbest < cm) Add(child, false, "a folder inside the publisher's folder");
                    }
                    if (!sharedVendor && best < NameMatch.Vendor) Add(e, false, "the publisher's folder, no other installed program shares it");
                    break;
            }
        }
        return found.OrderByDescending(i => i.Tag == "high").ThenByDescending(i => i.SizeBytes).ToList();
    }

    /// <summary>"High confidence: named exactly like the program", in the UI language.</summary>
    public static string Confidence(bool high, string reason) => L.T(high ? "High confidence: " : "Low confidence: ") + L.T(reason);

    /// <summary>The reason without its confidence prefix, first letter capitalized.</summary>
    public static string StripConfidence(string reason)
    {
        foreach (var p in new[] { L.T("High confidence: "), L.T("Low confidence: ") })
            if (reason.StartsWith(p, StringComparison.Ordinal)) reason = reason[p.Length..];
        return reason.Length > 0 ? char.ToUpper(reason[0], L.Culture) + reason[1..] : reason;
    }
}
