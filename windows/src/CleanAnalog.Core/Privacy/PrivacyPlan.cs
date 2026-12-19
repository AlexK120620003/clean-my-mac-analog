using CleanAnalog.Core.Browsers;
using CleanAnalog.Core.FileSystem;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Safety;
using CleanAnalog.Core.Services;

namespace CleanAnalog.Core.Privacy;

public enum BrowserDataKind { Cache, History, Downloads, Autofill, Cookies }

/// <summary>Counts rows in a browser database without touching it (Windows: a temporary copy opened read-only).</summary>
public interface IBrowserDbReader
{
    long? Count(string dbPath, string sql);
}

/// <summary>Runs delete statements on a browser database in one transaction. Statements for missing tables are skipped; the first error rolls everything back.</summary>
public interface IBrowserDbEditor
{
    /// <summary>Returns null on success, else the reason nothing changed.</summary>
    string? Execute(string dbPath, IReadOnlyList<string> statements);
}

/// <summary>Explorer's most-recently-used lists in HKCU (RecentDocs, RunMRU, TypedPaths...).</summary>
public interface IRecentRegistry
{
    /// <summary>Number of entries, or null when the key does not exist.</summary>
    int? Count(string subKey);
    /// <summary>Backs the key up (reg export) to <paramref name="backupFile"/>, then removes its entries. Returns null on success.</summary>
    string? Clear(string subKey, string backupFile);
}

/// <summary>Windows clipboard history (Win+V).</summary>
public interface IClipboardHistory
{
    bool IsHistoryEnabled { get; }
    int? Count();
    /// <summary>Clears the history and the current clipboard. Returns null on success.</summary>
    string? Clear();
}

/// <summary>A database change that is part of a privacy row. It cannot be undone.</summary>
public sealed record DbEdit(string DbPath, IReadOnlyList<string> Statements, string Browser);

public static class PrivacyKinds
{
    public static string Label(BrowserDataKind k) => k switch
    {
        BrowserDataKind.Cache => "Cache",
        BrowserDataKind.History => "History",
        BrowserDataKind.Downloads => "Downloads list",
        BrowserDataKind.Autofill => "Autofill form entries",
        _ => "Cookies",
    };

    public static Risk RiskOf(BrowserDataKind k) => k switch
    {
        BrowserDataKind.Cache => Risk.Safe,
        BrowserDataKind.Cookies => Risk.Caution,
        _ => Risk.Review,
    };
}

/// <summary>
/// Everything Privacy can clear, as rows: browser data per profile (files go to the Recycle Bin,
/// shared databases are edited in place), recent items lists, and the clipboard history.
/// </summary>
public sealed record PrivacyPlan(
    ScanResult Result,
    IReadOnlyDictionary<string, IReadOnlyList<ScanItem>> Parts,
    IReadOnlyDictionary<string, DbEdit> DbEdits,
    IReadOnlyDictionary<string, string> RegistryKeys,
    IReadOnlySet<string> RunningBrowsers)
{
    /// <summary>Row id to its English name, for journal titles (row names are in the UI language).</summary>
    public IReadOnlyDictionary<string, string> EnglishNames { get; init; } = new Dictionary<string, string>();

    public const string ClipboardTag = "clipboard";
    public const string DbTag = "db-edit";
    public const string RegistryTag = "registry";
}

public sealed class PrivacyScanner
{
    public const string ModuleId = "privacy";
    readonly PathEnvironment _env;
    readonly SafetyPolicy _policy;
    readonly IProcessNames _processes;
    readonly DirectorySizer _sizer;
    readonly IBrowserDbReader _db;
    readonly IRecentRegistry? _registry;
    readonly IClipboardHistory? _clipboard;
    readonly Dictionary<string, string> _english = [];

    public PrivacyScanner(PathEnvironment env, SafetyPolicy policy, IProcessNames processes, DirectorySizer sizer, IBrowserDbReader db,
        IRecentRegistry? registry = null, IClipboardHistory? clipboard = null)
    {
        _env = env; _policy = policy; _processes = processes; _sizer = sizer; _db = db; _registry = registry; _clipboard = clipboard;
    }

    /// <summary>Recent-items lists in HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer.</summary>
    public static readonly IReadOnlyList<(string SubKey, string Title, string Reason)> RegistryLists =
    [
        (@"Software\Microsoft\Windows\CurrentVersion\Explorer\RecentDocs", "Recent documents list", "Files you opened, as Explorer remembers them."),
        (@"Software\Microsoft\Windows\CurrentVersion\Explorer\RunMRU", "Run box history", "Commands typed in the Run box (Win+R)."),
        (@"Software\Microsoft\Windows\CurrentVersion\Explorer\TypedPaths", "Explorer address bar", "Paths typed in File Explorer's address bar."),
        (@"Software\Microsoft\Windows\CurrentVersion\Explorer\ComDlg32\OpenSavePidlMRU", "Open and Save dialogs", "Files picked in Open and Save dialogs."),
        (@"Software\Microsoft\Windows\CurrentVersion\Explorer\ComDlg32\LastVisitedPidlMRU", "Folders in Open and Save dialogs", "Folders apps last used in Open and Save dialogs."),
    ];

    public PrivacyPlan Scan(IProgress<ScanProgress>? progress = null, CancellationToken ct = default)
    {
        var started = DateTimeOffset.Now;
        _english.Clear();
        var rows = new List<ScanItem>();
        var parts = new Dictionary<string, IReadOnlyList<ScanItem>>();
        var edits = new Dictionary<string, DbEdit>();
        var regKeys = new Dictionary<string, string>();
        var running = _processes.Running();
        var runningBrowsers = new HashSet<string>();

        foreach (var b in BrowserCatalog.All)
        {
            ct.ThrowIfCancellationRequested();
            progress?.Report(new ScanProgress(null, rows.Count, rows.Sum(r => r.SizeBytes), null, b.Name));
            bool isRunning = running.Contains(b.Process);
            var profiles = BrowserCatalog.Profiles(b, _env);
            if (profiles.Count == 0) continue;
            if (isRunning) runningBrowsers.Add(b.Id);
            foreach (var (profile, path) in profiles)
            {
                var profileLabel = profiles.Count > 1 ? profile : null;
                foreach (var row in b.Family == BrowserFamily.Firefox ? Firefox(b, profileLabel, path, isRunning, parts, edits) : Chromium(b, profileLabel, path, isRunning, parts, edits))
                    rows.Add(row);
            }
        }

        // Recent items: Explorer's Recent folder and jump lists.
        var recent = Path.Combine(_env.RoamingAppData, "Microsoft", "Windows", "Recent");
        AddFolderRow(rows, parts, "recent", "Recent files", recent, "*.lnk", L.T("Shortcuts to files you opened, shown in Quick access and Start."), Risk.Review);
        AddFolderRow(rows, parts, "recent", "Jump lists", Path.Combine(recent, "AutomaticDestinations"), "*", L.T("Recent and pinned files apps show when you right-click them on the taskbar. Pinned entries go too."), Risk.Review);
        AddFolderRow(rows, parts, "recent", "Custom jump lists", Path.Combine(recent, "CustomDestinations"), "*", L.T("Tasks and recent items apps add to their taskbar menus."), Risk.Review);

        if (_registry != null)
        {
            foreach (var (key, title, reason) in RegistryLists)
            {
                int? n;
                try { n = _registry.Count(key); } catch { n = null; }
                if (n is not > 0) continue;
                var row = new ScanItem
                {
                    Id = ScanItem.MakeId(ModuleId, "reg:" + key),
                    Path = "HKCU\\" + key,
                    Name = L.T(title),
                    ModuleId = ModuleId,
                    CategoryId = "recent",
                    Risk = Risk.Review,
                    Reason = L.T(reason) + " " + L.T("A backup is saved first."),
                    Detail = Fmt.Count(n.Value, "entry", "entries") + " · " + L.T("registry"),
                    Tag = PrivacyPlan.RegistryTag,
                }.Normalized();
                rows.Add(row);
                regKeys[row.Id] = key;
                _english[row.Id] = title;
            }
        }

        if (_clipboard != null)
        {
            int? count = null;
            try { count = _clipboard.Count(); } catch { }
            // An empty history has nothing to clear (it stays listed only while its size is unknown).
            if (count > 0 || (count == null && _clipboard.IsHistoryEnabled))
            {
                var clip = new ScanItem
                {
                    Id = ScanItem.MakeId(ModuleId, "clipboard"),
                    Path = "Clipboard",
                    Name = L.T("Clipboard history"),
                    ModuleId = ModuleId,
                    CategoryId = "clipboard",
                    Risk = Risk.Review,
                    Reason = L.T("Text and pictures you copied (Win+V). Pinned items stay."),
                    Detail = count is { } c ? Fmt.Count(c, "item") : L.T("History is on"),
                    Tag = PrivacyPlan.ClipboardTag,
                }.Normalized();
                rows.Add(clip);
                _english[clip.Id] = "Clipboard history";
            }
        }

        return new PrivacyPlan(new ScanResult(rows, started, DateTimeOffset.Now, []), parts, edits, regKeys, runningBrowsers)
        {
            EnglishNames = new Dictionary<string, string>(_english),
        };
    }

    IEnumerable<ScanItem> Chromium(BrowserInfo b, string? profile, string dir, bool running, Dictionary<string, IReadOnlyList<ScanItem>> parts, Dictionary<string, DbEdit> edits)
    {
        string P(string rel) => Path.Combine(dir, rel);
        var cacheRoot = BrowserCatalog.CacheProfileDir(b, _env, dir) ?? dir;
        var cacheDirs = new[] { Path.Combine(cacheRoot, "Cache"), P("Code Cache"), P("GPUCache") }.Distinct(StringComparer.OrdinalIgnoreCase);
        if (Row(b, profile, BrowserDataKind.Cache, cacheDirs, null, L.T("Web pages and images saved to load sites faster. You stay signed in."), running, parts) is { } c) yield return c;

        var history = P("History");
        long? pages = File.Exists(history) ? SafeCount(history, "SELECT COUNT(*) FROM urls") : null;
        long? downloads = File.Exists(history) ? SafeCount(history, "SELECT COUNT(*) FROM downloads") : null;
        var detail = string.Join(", ", new[] { pages is { } p ? Fmt.Count((int)Math.Min(int.MaxValue, p), "page") : null, downloads is { } d ? Fmt.Count((int)Math.Min(int.MaxValue, d), "download") : null }.Where(s => s != null));
        if (Row(b, profile, BrowserDataKind.History, [history, P("History-journal"), P("Visited Links"), P("Top Sites"), P("Top Sites-journal")],
                detail, L.F("Sites you visited and the downloads list. {0} starts a fresh history.", b.Name), running, parts) is { } h) yield return h;

        var cookieFiles = new[] { P("Network\\Cookies"), P("Network\\Cookies-journal"), P("Cookies"), P("Cookies-journal") };
        var cookieDb = cookieFiles.FirstOrDefault(f => File.Exists(f) && !f.EndsWith("-journal"));
        long? cookies = cookieDb != null ? SafeCount(cookieDb, "SELECT COUNT(*) FROM cookies") : null;
        if (Row(b, profile, BrowserDataKind.Cookies, cookieFiles, cookies is { } ck ? Fmt.Count((int)ck, "cookie") : null,
                L.F("Clearing cookies signs you out of every website in {0}.", b.Name), running, parts) is { } k) yield return k;

        var webData = P("Web Data");
        if (File.Exists(webData))
        {
            var n = SafeCount(webData, "SELECT COUNT(*) FROM autofill");
            if (n is > 0)
            {
                var row = DbRow(b, profile, BrowserDataKind.Autofill, webData, Fmt.Count((int)n, "entry", "entries"),
                    L.T("Words you typed into forms. Saved cards, addresses and passwords stay."), running);
                edits[row.Id] = new DbEdit(webData, ["DELETE FROM autofill", "DELETE FROM autofill_sync_metadata"], b.Name);
                yield return row;
            }
        }
    }

    IEnumerable<ScanItem> Firefox(BrowserInfo b, string? profile, string dir, bool running, Dictionary<string, IReadOnlyList<ScanItem>> parts, Dictionary<string, DbEdit> edits)
    {
        string P(string rel) => Path.Combine(dir, rel);
        var cacheDir = BrowserCatalog.CacheProfileDir(b, _env, dir);
        if (cacheDir != null && Row(b, profile, BrowserDataKind.Cache, [Path.Combine(cacheDir, "cache2")], null,
                L.T("Web pages and images saved to load sites faster. You stay signed in."), running, parts) is { } c) yield return c;

        var places = P("places.sqlite");
        if (File.Exists(places))
        {
            var n = SafeCount(places, "SELECT COUNT(*) FROM moz_places WHERE visit_count > 0");
            if (n is > 0)
            {
                var row = DbRow(b, profile, BrowserDataKind.History, places, Fmt.Count((int)n, "page"),
                    L.T("Sites you visited and the downloads list. Bookmarks share this file and stay."), running);
                edits[row.Id] = new DbEdit(places,
                [
                    "DELETE FROM moz_historyvisits",
                    "DELETE FROM moz_inputhistory",
                    "DELETE FROM moz_annos WHERE anno_attribute_id IN (SELECT id FROM moz_anno_attributes WHERE name LIKE 'downloads/%')",
                    "DELETE FROM moz_places WHERE id NOT IN (SELECT fk FROM moz_bookmarks WHERE fk IS NOT NULL) AND id NOT IN (SELECT place_id FROM moz_annos)",
                    "UPDATE moz_places SET visit_count = 0, last_visit_date = NULL, frecency = 0",
                ], b.Name);
                yield return row;
            }
        }

        var cookieDb = P("cookies.sqlite");
        long? cookies = File.Exists(cookieDb) ? SafeCount(cookieDb, "SELECT COUNT(*) FROM moz_cookies") : null;
        if (Row(b, profile, BrowserDataKind.Cookies, [cookieDb, P("cookies.sqlite-wal"), P("cookies.sqlite-shm")], cookies is { } ck ? Fmt.Count((int)ck, "cookie") : null,
                L.F("Clearing cookies signs you out of every website in {0}.", b.Name), running, parts) is { } k) yield return k;

        var forms = P("formhistory.sqlite");
        long? fn = File.Exists(forms) ? SafeCount(forms, "SELECT COUNT(*) FROM moz_formhistory") : null;
        if (Row(b, profile, BrowserDataKind.Autofill, [forms, P("formhistory.sqlite-wal"), P("formhistory.sqlite-shm")], fn is { } f ? Fmt.Count((int)f, "entry", "entries") : null,
                L.T("Words you typed into forms. Saved logins stay."), running, parts) is { } a) yield return a;
    }

    long? SafeCount(string db, string sql)
    {
        try { return _db.Count(db, sql); } catch { return null; }
    }

    static string RowNameEnglish(string? profile, BrowserDataKind k) => profile == null ? PrivacyKinds.Label(k) : $"{PrivacyKinds.Label(k)} · {profile}";

    /// <summary>The row name in the UI language; the English one is kept for the journal.</summary>
    string RowName(string id, string? profile, BrowserDataKind k)
    {
        _english[id] = RowNameEnglish(profile, k);
        return profile == null ? L.T(PrivacyKinds.Label(k), "browser") : $"{L.T(PrivacyKinds.Label(k), "browser")} · {profile}";
    }

    ScanItem? Row(BrowserInfo b, string? profile, BrowserDataKind kind, IEnumerable<string> paths, string? count, string reason, bool running,
        Dictionary<string, IReadOnlyList<ScanItem>> parts)
    {
        var ps = new List<ScanItem>();
        foreach (var p in paths.Distinct(StringComparer.OrdinalIgnoreCase))
        {
            if (!File.Exists(p) && !Directory.Exists(p)) continue;
            var root = Path.GetDirectoryName(p)!;
            if (!_policy.Check(p, new RemovalScope { AllowedRoots = [root] }).Allowed) continue;
            var size = _sizer.Measure(p);
            if (size.Bytes <= 0 && kind == BrowserDataKind.Cache) continue;
            ps.Add(new ScanItem
            {
                Path = p, SizeBytes = size.Bytes, IsDirectory = Directory.Exists(p), ModuleId = ModuleId, CategoryId = "browser:" + b.Id,
                Risk = PrivacyKinds.RiskOf(kind), Reason = reason, Root = root,
                LastUsed = size.NewestWriteUtc == DateTime.MinValue ? null : new DateTimeOffset(DateTime.SpecifyKind(size.NewestWriteUtc, DateTimeKind.Utc)),
            }.Normalized());
        }
        if (ps.Count == 0) return null;
        var risk = PrivacyKinds.RiskOf(kind);
        var id = ScanItem.MakeId(ModuleId, $"{b.Id}|{profile}|{kind}");
        var row = new ScanItem
        {
            Id = id,
            Path = ps[0].Path,
            Name = RowName(id, profile, kind),
            SizeBytes = ps.Sum(p => p.SizeBytes),
            IsDirectory = kind == BrowserDataKind.Cache,
            ModuleId = ModuleId,
            CategoryId = "browser:" + b.Id,
            Risk = risk,
            SelectedByDefault = risk == Risk.Safe && !running,
            Reason = reason,
            LastUsed = ps.Max(p => p.LastUsed),
            Detail = string.Join(" · ", new[] { count, running ? L.T("Must be closed") : null, kind == BrowserDataKind.Cache ? null : L.T("Files go to the Recycle Bin") }.Where(s => !string.IsNullOrEmpty(s))),
            Tag = running ? "running:" + b.Name : kind.ToString(),
        }.Normalized();
        parts[row.Id] = ps;
        return row;
    }

    ScanItem DbRow(BrowserInfo b, string? profile, BrowserDataKind kind, string db, string count, string reason, bool running) => new ScanItem
    {
        Id = ScanItem.MakeId(ModuleId, $"{b.Id}|{profile}|{kind}"),
        Path = db,
        Name = RowName(ScanItem.MakeId(ModuleId, $"{b.Id}|{profile}|{kind}"), profile, kind),
        SizeBytes = 0,
        ModuleId = ModuleId,
        CategoryId = "browser:" + b.Id,
        Risk = PrivacyKinds.RiskOf(kind),
        Reason = reason,
        Detail = string.Join(" · ", new[] { count, running ? L.T("Must be closed") : null, L.T("Removed from the browser's database, cannot be undone") }.Where(s => s != null)),
        Tag = running ? "running:" + b.Name : PrivacyPlan.DbTag,
    }.Normalized();

    void AddFolderRow(List<ScanItem> rows, Dictionary<string, IReadOnlyList<ScanItem>> parts, string category, string title, string folder, string pattern, string reason, Risk risk)
    {
        if (!Directory.Exists(folder)) return;
        List<FileInfo> files;
        try { files = new DirectoryInfo(folder).EnumerateFiles(pattern).Where(f => !f.Name.Equals("desktop.ini", StringComparison.OrdinalIgnoreCase) && (f.Attributes & FileAttributes.ReparsePoint) == 0).ToList(); }
        catch { return; }
        var ps = files.Where(f => _policy.Check(f.FullName, new RemovalScope { AllowedRoots = [folder] }).Allowed)
            .Select(f => new ScanItem
            {
                Path = f.FullName, SizeBytes = _sizer.Measure(f.FullName).Bytes, ModuleId = ModuleId, CategoryId = category, Risk = risk, Reason = reason, Root = folder,
                LastUsed = new DateTimeOffset(DateTime.SpecifyKind(f.LastWriteTimeUtc, DateTimeKind.Utc)),
            }.Normalized()).ToList();
        if (ps.Count == 0) return;
        var row = new ScanItem
        {
            Id = ScanItem.MakeId(ModuleId, "folder:" + folder),
            Path = folder,
            Name = L.T(title),
            SizeBytes = ps.Sum(p => p.SizeBytes),
            IsDirectory = true,
            ModuleId = ModuleId,
            CategoryId = category,
            Risk = risk,
            Reason = reason,
            LastUsed = ps.Max(p => p.LastUsed),
            Detail = Fmt.Count(ps.Count, "item") + " · " + L.T("files go to the Recycle Bin"),
        }.Normalized();
        rows.Add(row);
        _english[row.Id] = title;
        parts[row.Id] = ps;
    }

    /// <summary>Removal scope for the file parts of a plan: exactly their folders.</summary>
    public static RemovalScope Scope(IEnumerable<ScanItem> parts) =>
        new() { AllowedRoots = parts.Where(p => p.Root != null).Select(p => p.Root!).Distinct(StringComparer.OrdinalIgnoreCase).ToList() };
}
