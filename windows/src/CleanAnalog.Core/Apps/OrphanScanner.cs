using CleanAnalog.Core.FileSystem;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Paths;

namespace CleanAnalog.Core.Apps;

/// <summary>Where a shortcut points.</summary>
public sealed record ShortcutInfo(string? Target, string? Arguments);

/// <summary>Reads .lnk files (IShellLink on Windows, a fake in tests and demo mode).</summary>
public interface IShortcutResolver
{
    ShortcutInfo? Resolve(string lnkPath);
}

/// <summary>A "Probably Zoom" heading on the Leftovers screen.</summary>
public sealed record OrphanGroup(string Key, string Name, string Description, bool High);

public sealed record OrphanScanResult(ScanResult Result, IReadOnlyDictionary<string, OrphanGroup> Groups);

/// <summary>
/// Leftovers of programs that are no longer installed (spec 16, Windows notes). Evidence that a
/// program lived here gives High confidence: a Store package folder with no package, a Programs
/// folder with no program inside, a Start menu shortcut to a missing program, or the same name in
/// two places that nothing touched for months. A bare folder name alone stays Low.
/// Nothing is pre-selected: matching is a guess.
/// </summary>
public sealed class OrphanScanner
{
    public const string ModuleId = "leftovers";
    public const string BrokenEntriesKey = "~broken-uninstall";
    public static readonly int StillUsedDays = 30;
    public static readonly int QuietDays = 90;

    readonly PathEnvironment _env;
    readonly DirectorySizer _sizer;
    readonly IShortcutResolver _shortcuts;

    public OrphanScanner(PathEnvironment env, DirectorySizer sizer, IShortcutResolver shortcuts)
    {
        _env = env; _sizer = sizer; _shortcuts = shortcuts;
    }

    sealed record Candidate(FolderEntry Entry, string GroupKey, string GroupName, bool Evidence, string Reason, SizeResult Size, bool Valuable = false);

    /// <param name="apps">Installed programs (registry and Store).</param>
    /// <param name="packageFamilies">Installed Store package family names; null when the list could not be read (then Store data is skipped).</param>
    /// <param name="running">Running process names ("app.exe").</param>
    public OrphanScanResult Scan(IReadOnlyList<AppKeys> apps, IReadOnlySet<string>? packageFamilies, IReadOnlySet<string> running,
        IProgress<ScanProgress>? progress = null, CancellationToken ct = default, DateTimeOffset? now = null)
    {
        var started = DateTimeOffset.Now;
        var clock = now ?? DateTimeOffset.Now;
        var index = FolderIndex.Build(_env, ct);
        var runningNorm = running.Select(r => AppNames.Norm(Path.GetFileNameWithoutExtension(r))).Where(n => n.Length >= 3).ToHashSet();
        var candidates = new List<Candidate>();
        int done = 0, total = index.Entries.Count;

        bool Owned(FolderEntry e, string name)
        {
            if (apps.Any(a => a.Match(name) != NameMatch.None || a.LivesIn(e.Path))) return true;
            // Update caches such as "obsidian-updater" belong to the app without the suffix.
            var bare = System.Text.RegularExpressions.Regex.Replace(name, @"[-_ .]?updater$", "", System.Text.RegularExpressions.RegexOptions.IgnoreCase);
            if (bare.Length >= 3 && bare != name && apps.Any(a => a.Match(bare) != NameMatch.None)) return true;
            return runningNorm.Contains(AppNames.Norm(name));
        }

        double IdleDays(SizeResult s, FolderEntry e)
        {
            var newest = s.NewestWriteUtc > DateTime.MinValue ? s.NewestWriteUtc : e.LastWriteUtc;
            return (clock.UtcDateTime - newest).TotalDays;
        }

        foreach (var e in index.Entries)
        {
            ct.ThrowIfCancellationRequested();
            done++;
            if (done % 8 == 0) progress?.Report(new ScanProgress(e.Path, candidates.Count, candidates.Sum(c => c.Size.Bytes), (double)done / Math.Max(1, total)));
            switch (e.Root.Id)
            {
                case "packages":
                {
                    if (packageFamilies == null || !e.IsDirectory || !AppNames.LooksLikePackageFamily(e.Name)) break;
                    if (packageFamilies.Contains(e.Name)) break;
                    if (e.Name.StartsWith("Microsoft", StringComparison.OrdinalIgnoreCase) || e.Name.StartsWith("Windows", StringComparison.OrdinalIgnoreCase)
                        || e.Name.StartsWith("MicrosoftWindows", StringComparison.OrdinalIgnoreCase)) break;
                    var size = _sizer.Measure(e.Path, ct);
                    if (IdleDays(size, e) < StillUsedDays) break;
                    var name = AppNames.GuessName(e.Name);
                    candidates.Add(new(e, AppNames.Norm(name), name, true, "Store app data, and no installed package has this name", size));
                    break;
                }
                case "programs":
                {
                    if (!e.IsDirectory || AppNames.IsShared(e.Name) || Owned(e, e.Name)) break;
                    var size = _sizer.Measure(e.Path, ct);
                    if (IdleDays(size, e) < StillUsedDays) break;
                    bool hasExe = HasPrograms(e.Path);
                    candidates.Add(new(e, AppNames.Norm(e.Name), e.Name, !hasExe,
                        hasExe ? "Has programs inside but no uninstall entry, maybe a portable app" : "No program left inside, and nothing installed uses it", size));
                    break;
                }
                case "startmenu" or "startmenu-all":
                {
                    if (e.IsDirectory)
                    {
                        // A Start menu folder whose shortcuts all point to missing programs.
                        if (AppNames.IsShared(e.Name) || Owned(e, e.Name)) break;
                        var links = SafeFiles(e.Path, "*.lnk");
                        if (links.Count == 0 || !links.All(IsBroken)) break;
                        var size = _sizer.Measure(e.Path, ct);
                        candidates.Add(new(e, AppNames.Norm(e.Name), e.Name, true, "Start menu folder whose shortcuts point to missing programs", size));
                    }
                    else
                    {
                        var name = Path.GetFileNameWithoutExtension(e.Name);
                        if (!IsBroken(e.Path)) break;
                        var size = _sizer.Measure(e.Path, ct);
                        candidates.Add(new(e, AppNames.Norm(name), name, true, "Shortcut to a program that is gone", size));
                    }
                    break;
                }
                default: // roaming, local, locallow, programdata
                {
                    if (!e.IsDirectory || AppNames.IsShared(e.Name) || AppNames.LooksLikePackageFamily(e.Name)) break;
                    if (e.Root.Id == "local" && (e.Name.Equals("Programs", StringComparison.OrdinalIgnoreCase) || e.Name.Equals("Packages", StringComparison.OrdinalIgnoreCase))) break;
                    if (Owned(e, e.Name)) break;
                    var size = _sizer.Measure(e.Path, ct);
                    if (IdleDays(size, e) < StillUsedDays) break;
                    var saves = ValuableContent.LooksLikeSaves(e.Path) || e.Name.Contains("save", StringComparison.OrdinalIgnoreCase);
                    candidates.Add(new(e, AppNames.Norm(e.Name), e.Name, false,
                        saves ? "Looks like saved games. Keep it if you might play again" : "No installed program has this name", size, saves));
                    break;
                }
            }
        }

        // Group, then decide confidence per group.
        var items = new List<ScanItem>();
        var groups = new Dictionary<string, OrphanGroup>();
        foreach (var g in candidates.Where(c => c.GroupKey.Length >= 3).GroupBy(c => c.GroupKey))
        {
            var list = g.ToList();
            bool evidence = list.Any(c => c.Evidence);
            bool twoDataPlaces = list.Count(c => c.Entry.Root.Id is "roaming" or "local" or "locallow" or "programdata") >= 2;
            double idle = list.Min(c => IdleDays(c.Size, c.Entry));
            bool quiet = idle >= QuietDays;
            bool valuable = list.Any(c => c.Valuable);
            bool high = !valuable && (evidence || (twoDataPlaces && quiet));
            var name = list.Select(c => c.GroupName).OrderByDescending(n => n.Any(char.IsUpper)).ThenBy(n => n.Length).First();
            // Reasons are English keys; the shown texts are whole translated sentences.
            string why = valuable ? L.T(list.First(c => c.Valuable).Reason + ".") : evidence ? L.T(list.First(c => c.Evidence).Reason + ".")
                : twoDataPlaces ? (quiet ? L.F("Found in {0} places, nothing changed for {1}.", list.Count, Months(idle)) : L.F("Found in {0} places, but it changed recently.", list.Count))
                : quiet ? L.F("{0}, unchanged for {1}.", L.T(list[0].Reason), Months(idle)) : L.T(list[0].Reason + ".");
            groups[g.Key] = new OrphanGroup(g.Key, L.F("Probably {0}", name), L.T(high ? "High confidence." : "Low confidence.") + " " + why, high);
            foreach (var c in list)
            {
                var e = c.Entry;
                var newest = c.Size.NewestWriteUtc > DateTime.MinValue ? c.Size.NewestWriteUtc : e.LastWriteUtc;
                items.Add(new ScanItem
                {
                    Path = e.Path,
                    Name = e.IsDirectory ? e.Name : Path.GetFileNameWithoutExtension(e.Name),
                    IsDirectory = e.IsDirectory,
                    SizeBytes = c.Size.Bytes,
                    ModuleId = ModuleId,
                    CategoryId = g.Key,
                    Risk = high ? Risk.Review : Risk.Caution,
                    SelectedByDefault = false,
                    Reason = L.T(c.Reason + "."),
                    LastUsed = new DateTimeOffset(newest, TimeSpan.Zero),
                    RequiresAdmin = e.Root.RequiresAdmin,
                    Tag = high ? "high" : "low",
                    Detail = L.T(e.Root.Title) + " · " + _env.Pretty(e.Path),
                }.Normalized());
            }
        }
        return new OrphanScanResult(new ScanResult(items.OrderByDescending(i => i.SizeBytes).ToList(), started, DateTimeOffset.Now, index.Inaccessible), groups);
    }

    /// <summary>Uninstall entries whose uninstaller file is gone (shown, not removed: they live in the registry).</summary>
    public static IReadOnlyList<ScanItem> BrokenEntries(IEnumerable<InstalledApp> apps, Func<string, bool> fileExists)
    {
        var list = new List<ScanItem>();
        foreach (var a in apps)
        {
            if (a.Source is AppSource.Store or AppSource.Msi || a.RegistryKey == null) continue;
            var cmd = CommandLine.Split(a.UninstallString ?? a.QuietUninstallString);
            if (cmd == null || !Path.IsPathFullyQualified(cmd.FileName) || CommandLine.IsMsiExec(cmd.FileName)) continue;
            var drive = Path.GetPathRoot(cmd.FileName);
            if (drive == null || !fileExists(drive)) continue; // a disconnected drive is not proof
            if (fileExists(cmd.FileName)) continue;
            list.Add(new ScanItem
            {
                Path = a.RegistryKey,
                Name = a.Name,
                ModuleId = ModuleId,
                CategoryId = BrokenEntriesKey,
                Risk = Risk.Review,
                Reason = L.T("Listed as installed, but its uninstaller is missing."),
                Detail = a.RegistryKey,
                Tag = "registry",
            }.Normalized());
        }
        return list;
    }

    bool IsBroken(string lnk)
    {
        var info = _shortcuts.Resolve(lnk);
        var target = info?.Target;
        if (string.IsNullOrWhiteSpace(target)) return false; // Store or advertised shortcut: no file target
        target = Environment.ExpandEnvironmentVariables(target);
        if (!Path.IsPathFullyQualified(target) || target.StartsWith(@"\\", StringComparison.Ordinal)) return false;
        var root = Path.GetPathRoot(target);
        if (root == null || !Directory.Exists(root)) return false;
        return FileProbe.Exists(target) == false;
    }

    static bool HasPrograms(string dir)
    {
        try
        {
            var opts = new EnumerationOptions { RecurseSubdirectories = true, MaxRecursionDepth = 2, IgnoreInaccessible = true, AttributesToSkip = FileAttributes.ReparsePoint };
            return Directory.EnumerateFiles(dir, "*.exe", opts).Any();
        }
        catch { return true; }
    }

    static List<string> SafeFiles(string dir, string pattern)
    {
        try { return Directory.EnumerateFiles(dir, pattern, new EnumerationOptions { RecurseSubdirectories = true, MaxRecursionDepth = 1, IgnoreInaccessible = true }).ToList(); }
        catch { return []; }
    }

    static string Months(double days) => days >= 60 ? L.Count((int)(days / 30.4), "month") : L.Count((int)days, "day");
}

/// <summary>Content that is worth more than it looks: saved games kept next to app data.</summary>
public static class ValuableContent
{
    static readonly HashSet<string> SaveFolders = new(StringComparer.OrdinalIgnoreCase)
        { "save", "saves", "savegames", "savegame", "saved", "saved games", "savedata", "save data", "savefiles" };
    static readonly string[] SaveExtensions = [".sav", ".save", ".sl2", ".ess", ".savegame"];

    public static bool LooksLikeSaves(string dir)
    {
        try
        {
            var opts = new EnumerationOptions { RecurseSubdirectories = true, MaxRecursionDepth = 2, IgnoreInaccessible = true, AttributesToSkip = FileAttributes.ReparsePoint };
            int n = 0;
            foreach (var p in Directory.EnumerateFileSystemEntries(dir, "*", opts))
            {
                if (++n > 400) break;
                var name = Path.GetFileName(p);
                if (SaveFolders.Contains(name)) return true;
                if (SaveExtensions.Any(x => name.EndsWith(x, StringComparison.OrdinalIgnoreCase))) return true;
            }
        }
        catch { }
        return false;
    }
}
