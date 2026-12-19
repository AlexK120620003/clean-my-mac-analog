using System.Collections.ObjectModel;
using System.IO;
using CleanAnalog.App.Modules.AiClutter;
using CleanAnalog.App.Modules.Common;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Browsers;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Journal;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Privacy;
using CleanAnalog.Core.Removal;
using CleanAnalog.Core.Safety;
using CleanAnalog.Core.Services;
using CleanAnalog.Platform.Privacy;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace CleanAnalog.App.Modules.Privacy;

/// <summary>
/// Privacy (spec 21): browser history, cookies, cache and form entries per browser and profile
/// (only while that browser is closed), recent items, clipboard history, and saved Wi-Fi networks.
/// </summary>
public sealed partial class PrivacyViewModel : PartsReviewViewModel
{
    public static PrivacyViewModel Shared { get; } = new();

    public override string ModuleId => PrivacyScanner.ModuleId;
    public override string Title => L.T("Privacy");
    public override string Subtitle => L.T("Browsing traces, recent items and the clipboard. Browsers must be closed.");
    public override string EmptyMessage => L.T("Finds history, cookies, cache and form entries of each browser and profile, Windows' recent items lists and the clipboard history. Only the cache is selected for you.");
    public override string EmptyGlyph => "\uE72E";
    public override string NothingFoundText => L.T("No browsing traces or recent items found.");
    public override string ActionLabel => L.T("Clear");

    PrivacyPlan? _plan;
    readonly HashSet<ScanItem> _keep = [];
    bool _lastDry;

    public WifiPanel Wifi { get; } = new();
    [ObservableProperty] bool _showWifi;
    [RelayCommand] async Task OpenWifiAsync() { ShowWifi = true; if (!Wifi.Loaded) await Wifi.LoadAsync(); }
    [RelayCommand] void CloseWifi() => ShowWifi = false;

    internal static PrivacyScanner CreateScanner(AppServices s) => s.IsDemo
        ? new PrivacyScanner(s.Env, s.Policy, new StaticProcessNames("msedge.exe"), s.Sizer, PrivacyDemo.Db, PrivacyDemo.Registry, PrivacyDemo.Clipboard)
        : new PrivacyScanner(s.Env, s.Policy, s.Processes, s.Sizer, new SqliteCopyReader(), new RegistryRecentLists(), new WindowsClipboardHistory());

    IBrowserDbEditor Editor => S.IsDemo ? PrivacyDemo.Editor : new SqliteBrowserEditor();
    IRecentRegistry Registry => S.IsDemo ? PrivacyDemo.Registry : new RegistryRecentLists();
    IClipboardHistory Clipboard => S.IsDemo ? PrivacyDemo.Clipboard : new WindowsClipboardHistory();

    protected override Task<ScanResult> ScanCoreAsync(IProgress<ScanProgress> progress, CancellationToken ct)
    {
        PrivacyDemo.Ensure(S.Env);
        var plan = CreateScanner(S).Scan(progress, ct);
        Use(plan);
        return Task.FromResult(plan.Result);
    }

    internal void Use(PrivacyPlan plan) { _plan = plan; Parts = plan.Parts; }

    protected override string GroupKeyOf(ScanItem item) => item.CategoryId;

    protected override (string Name, string Description, string Glyph) GroupInfo(string key, ScanItem sample)
    {
        if (key.StartsWith("browser:", StringComparison.Ordinal))
        {
            var b = BrowserCatalog.ById(key[8..]);
            var name = b?.Name ?? key[8..];
            var running = _plan?.RunningBrowsers.Contains(key[8..]) == true;
            return (name, running ? L.F("{0} is open. Quit it to clear its data; files in use cannot be cleared safely.", name) :
                L.F("Data {0} keeps about the sites you visit. Cookies keep you signed in, so clearing them signs you out.", name), "\uE774");
        }
        return key switch
        {
            "recent" => (L.T("Recent Items"), L.T("Lists of files and folders you opened, kept by File Explorer, Start and the taskbar. The files themselves stay."), "\uE81C"),
            "clipboard" => (L.T("Clipboard"), L.T("What you copied. Clipboard history keeps the last 25 items until you restart."), "\uE77F"),
            _ => (key, "", "\uE72E"),
        };
    }

    protected override IEnumerable<ReviewGroup> OrderGroups(IEnumerable<ReviewGroup> groups) =>
        groups.OrderBy(g => g.Key.StartsWith("browser:") ? 0 : g.Key == "recent" ? 1 : 2).ThenByDescending(g => g.Size);

    protected override string GroupNameOf(ScanItem item) => item.Tag is { Length: > 8 } t ? t[8..] : L.T("the browser");

    protected override string? IrreversibleNoteOf(ScanItem item) => item.Tag switch
    {
        PrivacyPlan.DbTag => L.T("History and form entries are deleted from the browser's database for good."),
        PrivacyPlan.ClipboardTag => L.T("Clipboard history is cleared for good."),
        _ => null,
    };

    protected override RemovalScope ScopeFor(IReadOnlyList<ScanItem> items) => PrivacyScanner.Scope(items);

    protected override async Task<IReadOnlyList<ScanItem>> HandleSpecialAsync(IReadOnlyList<ScanItem> items, bool dryRun)
    {
        _keep.Clear();
        _lastDry = dryRun;
        _doneDb = _doneRegistry = _doneClipboard = 0;
        var rest = new List<ScanItem>();
        var done = new List<string>();
        var doneEnglish = new List<string>();
        _failedNames.Clear();
        var errors = new List<OperationError>();
        foreach (var item in items)
        {
            if (_plan?.DbEdits.TryGetValue(item.Id, out var edit) == true)
            {
                var err = dryRun ? null : await Task.Run(() => Editor.Execute(edit.DbPath, edit.Statements));
                if (Record(item, err, done, doneEnglish, errors)) _doneDb++;
            }
            else if (_plan?.RegistryKeys.TryGetValue(item.Id, out var key) == true)
            {
                var backup = Path.Combine(S.ModuleDataDir(ModuleId), "backups", $"{DateTime.Now:yyyyMMdd-HHmmss}-{Path.GetFileName(key)}.reg");
                if (!dryRun) Directory.CreateDirectory(Path.GetDirectoryName(backup)!);
                var err = dryRun ? null : await Task.Run(() => Registry.Clear(key, backup));
                if (Record(item, err, done, doneEnglish, errors)) _doneRegistry++;
            }
            else if (item.Tag == PrivacyPlan.ClipboardTag)
            {
                var err = dryRun ? null : Clipboard.Clear();
                if (Record(item, err, done, doneEnglish, errors)) _doneClipboard++;
            }
            else rest.AddRange(ExpandParts([item]));
        }
        if (done.Count + errors.Count > 0)
        {
            S.Journal.Append(new OperationRecord
            {
                Module = ModuleId, Mode = "action", DryRun = dryRun, Succeeded = done.Count, Failed = errors.Count,
                Title = "Privacy · Clear · " + string.Join(", ", doneEnglish.Concat(errors.Select(e => e.Path))), Errors = errors,
            });
            if (rest.Count == 0)
            {
                if (dryRun) S.Toasts.Show(L.F("Dry run: {0} would be cleared. Nothing changed.", Fmt.Count(done.Count, "item")), L.T("Turn off dry run"), () => S.Navigation.Go("settings"));
                else if (errors.Count == 0) S.Toasts.Show(L.F("Cleared {0}.", string.Join(", ", done)));
                else S.Toasts.Error(L.F("Could not clear {0}: {1}", _failedNames[0], errors[0].Message));
            }
            else if (errors.Count > 0 && !dryRun) S.Toasts.Error(L.F("Could not clear {0}: {1}", _failedNames[0], errors[0].Message));
        }
        return rest;
    }

    /// <summary>English row name for the journal (row names on screen are in the UI language).</summary>
    string English(ScanItem item) => _plan?.EnglishNames.TryGetValue(item.Id, out var n) == true ? n : item.Name;

    /// <summary>Names of the rows that failed, as shown on screen (the journal keeps English).</summary>
    readonly List<string> _failedNames = [];

    bool Record(ScanItem item, string? err, List<string> done, List<string> doneEnglish, List<OperationError> errors)
    {
        if (err == null) { done.Add(item.Name); doneEnglish.Add(English(item)); return true; }
        errors.Add(new OperationError(English(item), err)); _failedNames.Add(item.Name); _keep.Add(item);
        return false;
    }

    // Rows cleared outside the Recycle Bin by the last Clear: they count in its toast, and Undo cannot bring them back.
    int _doneDb, _doneRegistry, _doneClipboard;

    /// <summary>Rows the user confirmed: files rows that went to the Recycle Bin plus what was cleared in place.</summary>
    protected override int RowsDone(IReadOnlyList<ScanItem> selected, RemoveReport report) =>
        RowsWithFilesDone(selected, report) + _doneDb + _doneRegistry + _doneClipboard;

    /// <summary>Says what was cleared for good, so the toast's Undo is not taken to cover it.</summary>
    protected override string? ReportNote(RemoveReport report)
    {
        var dry = report.DryRun;
        var notes = new List<string>();
        var forGood = new List<string>();
        bool db = _doneDb > 0, clip = _doneClipboard > 0;
        if (db || clip)
        {
            // Whole sentences per case, so each language can phrase them properly.
            var what = db && clip ? "both" : db ? "db" : "clip";
            var undo = !dry && report.CanUndo;
            notes.Add((what, dry, undo) switch
            {
                ("both", true, _) => L.T("History and form data and clipboard history would be cleared for good."),
                ("both", false, true) => L.T("History and form data and clipboard history were cleared for good; files can be undone."),
                ("both", false, false) => L.T("History and form data and clipboard history were cleared for good."),
                ("db", true, _) => L.T("History and form data would be cleared for good."),
                ("db", false, true) => L.T("History and form data were cleared for good; files can be undone."),
                ("db", false, false) => L.T("History and form data were cleared for good."),
                (_, true, _) => L.T("Clipboard history would be cleared for good."),
                (_, false, true) => L.T("Clipboard history was cleared for good; files can be undone."),
                _ => L.T("Clipboard history was cleared for good."),
            });
        }
        if (_doneRegistry > 0)
            notes.Add(dry ? L.T("Recent items lists would be cleared, with a backup.") : L.T("Recent items lists were cleared; a backup is saved."));
        return notes.Count == 0 ? null : string.Join(" ", notes);
    }

    protected override async Task AfterRemovalAsync(ISet<ScanItem> removed)
    {
        // A dry run of special rows only reaches here through the "nothing left for the remover" path.
        if (_lastDry) return;
        await base.AfterRemovalAsync(removed.Where(r => !_keep.Contains(r)).ToHashSet());
    }

    protected override void OnScanned(ScanResult result)
    {
        var running = _plan?.RunningBrowsers.Select(id => BrowserCatalog.ById(id)?.Name ?? id).ToList() ?? [];
        if (running.Count > 0)
            InaccessibleText = running.Count == 1
                ? L.F("{0} is open. Quit it and rescan to clear its data.", running[0])
                : L.F("{0} are open. Quit them and rescan to clear their data.", string.Join($" {L.T("and")} ", running));
        S.Badges.Set(ModuleId, null);
    }
}

public sealed partial class WifiRow(WifiProfile p) : ObservableObject
{
    public WifiProfile Profile { get; } = p;
    public string Name => Profile.Name;
    public string Status => Profile.Connected ? L.T("Connected now") : Profile.GroupPolicy ? L.T("Set by your organization") : L.T("Saved");
    public bool CanForget => !Profile.GroupPolicy;
    [ObservableProperty] bool _busy;
}

/// <summary>Saved Wi-Fi networks. Forgetting one runs netsh as administrator (one UAC prompt per network).</summary>
public sealed partial class WifiPanel : ObservableObject
{
    AppServices S => AppServices.Current;
    public ObservableCollection<WifiRow> Networks { get; } = [];
    [ObservableProperty] bool _loading;
    [ObservableProperty] string _message = "";
    public bool Loaded { get; private set; }

    [RelayCommand]
    public async Task LoadAsync()
    {
        Loading = true;
        try
        {
            var list = S.IsDemo ? PrivacyDemo.Wifi : await new NetshWifi(S.Commands).ListAsync();
            Networks.ReplaceWith((list ?? []).OrderByDescending(p => p.Connected).ThenBy(p => p.Name, StringComparer.OrdinalIgnoreCase).Select(p => new WifiRow(p)));
            Message = list == null ? L.T("Wi-Fi is not available on this PC (no adapter, or the WLAN service is off).")
                : list.Count == 0 ? L.T("No saved Wi-Fi networks.")
                : L.F("{0}. Windows joins these automatically when they are in range. Forget the ones you no longer use, such as hotels and cafés.", Fmt.Count(list.Count, "saved network"));
            Loaded = true;
        }
        catch (Exception ex) { Message = L.F("Could not list Wi-Fi networks: {0}", ex.Message); }
        finally { Loading = false; }
    }

    [RelayCommand]
    async Task ForgetAsync(WifiRow? row)
    {
        if (row == null || !row.CanForget || row.Busy) return;
        var dry = S.Settings.DryRun;
        PrivilegedCommand cmd;
        try { cmd = WifiParser.ForgetCommand(row.Name); }
        catch (ArgumentException) { S.Toasts.Error(L.F("\"{0}\" has characters that cannot be passed safely. Forget it in Settings > Network > Wi-Fi.", row.Name)); return; }
        var ok = await S.Dialogs.ConfirmAsync(new ConfirmRequest
        {
            Title = dry ? L.F("Simulate forgetting {0}?", row.Name) : L.F("Forget {0}?", row.Name),
            Message = L.T("Windows stops joining this network and deletes its saved password. You can join it again by entering the password.") +
                      (row.Profile.Connected ? " " + L.T("You are connected to it now, so you will be disconnected.") : ""),
            Notes = dry ? [L.T("Dry run is on, so nothing will change."), L.F("Would run as administrator: {0}", cmd.Display)]
                        : [L.T("Windows asks for administrator permission."), L.F("Runs: {0}", cmd.Display)],
            ConfirmText = dry ? L.T("Run dry run") : L.T("Forget network"),
            Destructive = !dry,
        });
        if (!ok) return;
        row.Busy = true;
        string? error = null;
        try
        {
            // The demo never touches the real Wi-Fi list.
            if (!dry && !S.IsDemo)
            {
                var r = await S.Elevated.RunAsync(cmd);
                if (!r.Ok) error = r.TimedOut ? "Timed out." : string.IsNullOrWhiteSpace(r.StdErr + r.StdOut) ? $"Exit code {r.ExitCode}" : (r.StdErr + r.StdOut).Trim();
            }
        }
        catch (Exception ex) { error = ex.Message; }
        finally { row.Busy = false; }
        S.Journal.Append(new OperationRecord
        {
            Module = "privacy", Mode = "action", DryRun = dry, Succeeded = error == null ? 1 : 0, Failed = error == null ? 0 : 1,
            Title = $"Privacy · Forget Wi-Fi · {row.Name}", Errors = error == null ? [] : [new OperationError(row.Name, error)],
        });
        if (dry) { S.Toasts.Show(L.F("Dry run: {0} would be forgotten. Nothing changed.", row.Name), L.T("Turn off dry run"), () => S.Navigation.Go("settings")); return; }
        if (error != null) { S.Toasts.Error(L.F("Could not forget {0}: {1}", row.Name, error == "Timed out." ? L.T(error) : error)); return; }
        Networks.Remove(row);
        Message = Networks.Count == 0 ? L.T("No saved Wi-Fi networks.")
            : L.F("{0}. Windows joins these automatically when they are in range. Forget the ones you no longer use, such as hotels and cafés.", Fmt.Count(Networks.Count, "saved network"));
        S.Toasts.Show(L.F("Forgot {0}.", row.Name));
    }

    [RelayCommand] void OpenSettings() => ShellActions.OpenSettings("ms-settings:network-wifisettings");
}

/// <summary>Privacy as a Smart Scan area (read-only): counts traces, never clears.</summary>
public sealed class PrivacySmartScan : ISmartScanSource
{
    public string ModuleId => PrivacyScanner.ModuleId;
    public int Order => 80;

    public Task<SmartScanFinding?> ScanAsync(IProgress<ScanProgress>? progress, CancellationToken ct) => Task.Run(() =>
    {
        var s = AppServices.Current;
        PrivacyDemo.Ensure(s.Env);
        var plan = PrivacyViewModel.CreateScanner(s).Scan(progress, ct);
        Ui.Post(() => { PrivacyViewModel.Shared.Use(plan); PrivacyViewModel.Shared.LoadResult(plan.Result); });
        var items = plan.Result.Items;
        var browsers = items.Select(i => i.CategoryId).Where(c => c.StartsWith("browser:")).Distinct().Count();
        // Row names are in the UI language: compare with the same translation.
        var histories = items.Count(i => i.Name.StartsWith(L.T("History", "browser")) || i.Name.StartsWith(L.T("Cookies")));
        string summary = items.Count == 0 ? L.T("No browsing traces found.")
            : L.F("History and cookies in {0}, {1}.", Fmt.Count(browsers, "browser"), Fmt.Count(items.Count(i => i.CategoryId == "recent"), "recent items list")) +
              (plan.RunningBrowsers.Count > 0 ? " " + L.T("Some browsers are open.") : "");
        return (SmartScanFinding?)new SmartScanFinding(ModuleId, "Privacy", summary, plan.Result.TotalBytes, items.Count, [], histories > 0);
    }, ct);
}

/// <summary>Demo browser profiles on the demo machine, and fakes for databases, registry, clipboard and Wi-Fi.</summary>
public static class PrivacyDemo
{
    sealed class FakeDb : IBrowserDbReader
    {
        public long? Count(string dbPath, string sql) =>
            sql.Contains("downloads") ? 86 : sql.Contains("cookies") ? 1240 : sql.Contains("autofill") || sql.Contains("formhistory") ? 312 : 4820;
    }
    sealed class FakeEditor : IBrowserDbEditor { public string? Execute(string dbPath, IReadOnlyList<string> statements) => null; }
    sealed class FakeRegistry : IRecentRegistry
    {
        readonly HashSet<string> _cleared = [];
        public int? Count(string subKey) => _cleared.Contains(subKey) ? 0 : subKey.EndsWith("RecentDocs") ? 148 : subKey.EndsWith("RunMRU") ? 12 : subKey.EndsWith("TypedPaths") ? 7 : 25;
        public string? Clear(string subKey, string backupFile) { _cleared.Add(subKey); return null; }
    }
    sealed class FakeClipboard : IClipboardHistory
    {
        int _n = 18;
        public bool IsHistoryEnabled => true;
        public int? Count() => _n;
        public string? Clear() { _n = 0; return null; }
    }

    public static readonly IBrowserDbReader Db = new FakeDb();
    public static readonly IBrowserDbEditor Editor = new FakeEditor();
    public static readonly IRecentRegistry Registry = new FakeRegistry();
    public static readonly IClipboardHistory Clipboard = new FakeClipboard();
    public static readonly IReadOnlyList<WifiProfile> Wifi =
    [
        new("Home-5G", true), new("Airport_Free_WiFi", false), new("Hotel Marina Guest", false), new("Office", false, true),
        new("Cafe Central", false), new("iPhone (Alex)", false),
    ];

    public static void Ensure(PathEnvironment env) => DemoOnce.Ensure(env, "privacy-1", e =>
    {
        const long MB = 1_000_000;
        void Chromium(string userData, string profile, string cacheBase, int cacheMb)
        {
            var dir = Path.Combine(userData, profile);
            DemoSeeder.WriteFile(Path.Combine(cacheBase, profile, "Cache", "Cache_Data", "data_1"), cacheMb * MB, 1);
            DemoSeeder.WriteFile(Path.Combine(dir, "Code Cache", "js", "index"), cacheMb / 4 * MB, 1);
            DemoSeeder.WriteFile(Path.Combine(dir, "GPUCache", "data_0"), 4 * MB, 1);
            DemoSeeder.WriteFile(Path.Combine(dir, "History"), 18 * MB, 0);
            DemoSeeder.WriteFile(Path.Combine(dir, "Visited Links"), 1 * MB, 0);
            DemoSeeder.WriteFile(Path.Combine(dir, "Top Sites"), 200_000, 0);
            DemoSeeder.WriteFile(Path.Combine(dir, "Network", "Cookies"), 2 * MB, 0);
            DemoSeeder.WriteFile(Path.Combine(dir, "Web Data"), 3 * MB, 0);
        }
        var chrome = Path.Combine(e.LocalAppData, "Google", "Chrome", "User Data");
        Chromium(chrome, "Default", chrome, 640);
        Chromium(chrome, "Profile 1", chrome, 120);
        var edge = Path.Combine(e.LocalAppData, "Microsoft", "Edge", "User Data");
        Chromium(edge, "Default", edge, 210);
        var ffProfile = Path.Combine(e.RoamingAppData, "Mozilla", "Firefox", "Profiles", "x1y2.default-release");
        DemoSeeder.WriteFile(Path.Combine(ffProfile, "places.sqlite"), 10 * MB, 0);
        DemoSeeder.WriteFile(Path.Combine(ffProfile, "cookies.sqlite"), 1 * MB, 0);
        DemoSeeder.WriteFile(Path.Combine(ffProfile, "formhistory.sqlite"), 300_000, 3);
        DemoSeeder.WriteFile(Path.Combine(e.LocalAppData, "Mozilla", "Firefox", "Profiles", "x1y2.default-release", "cache2", "entries", "A1"), 180 * MB, 1);
        var recent = Path.Combine(e.RoamingAppData, "Microsoft", "Windows", "Recent");
        foreach (var (n, age) in new[] { ("Budget 2027.xlsx.lnk", 1), ("Contract draft.docx.lnk", 3), ("Passport scan.pdf.lnk", 9), ("Downloads.lnk", 0), ("IMG_2041.HEIC.lnk", 5) })
            DemoSeeder.WriteFile(Path.Combine(recent, n), 1_200, age);
        DemoSeeder.WriteFile(Path.Combine(recent, "AutomaticDestinations", "5f7b5f1e01b83767.automaticDestinations-ms"), 90_000, 1);
        DemoSeeder.WriteFile(Path.Combine(recent, "AutomaticDestinations", "f01b4d95cf55d32a.automaticDestinations-ms"), 160_000, 0);
        DemoSeeder.WriteFile(Path.Combine(recent, "CustomDestinations", "590aee7bdd69b59b.customDestinations-ms"), 40_000, 4);
    });
}
