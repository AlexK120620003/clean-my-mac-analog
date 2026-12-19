using System.IO;
using CleanAnalog.App.Modules.Common;
using CleanAnalog.App.Modules.Uninstaller;
using CleanAnalog.App.Services;
using CleanAnalog.App.Theme;
using CleanAnalog.Core.Apps;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Safety;

namespace CleanAnalog.App.Modules.Leftovers;

/// <summary>
/// App Leftovers (spec 16): data folders, empty program folders, Store package data and broken
/// shortcuts of programs that are no longer installed. Matching is a guess, so nothing is
/// selected for you, and everything goes to the Recycle Bin.
/// </summary>
public sealed class LeftoversViewModel : ReviewViewModel
{
    public static LeftoversViewModel Shared { get; } = new();

    IReadOnlyDictionary<string, OrphanGroup> _groups = new Dictionary<string, OrphanGroup>();

    public override string ModuleId => "leftovers";
    public override string Title => L.T("App Leftovers");
    public override string Subtitle => L.T("Settings, caches and shortcuts left behind by programs you removed.");
    public override string EmptyMessage => L.T("Looks in AppData, ProgramData, the Start menu and Store package data for folders of programs that are no longer installed. Nothing is removed until you review it.");
    public override string NothingFoundText => L.T("No leftovers found.");
    public override string ActionLabel => L.T("Move to Recycle Bin");
    public override bool ShowSelectSafe => false;
    public override string EmptyGlyph => Icons.Leftovers;

    public static string Caution => L.T("Matching is a guess. Shared frameworks and folders that another program still uses can look orphaned, so nothing is selected for you.");

    public event Action<ScanResult>? Scanned;

    protected override Task<ScanResult> ScanCoreAsync(IProgress<ScanProgress> progress, CancellationToken ct)
    {
        var (result, groups) = Run(progress, ct);
        _groups = groups;
        return Task.FromResult(result);
    }

    /// <summary>The whole scan, read-only. Also used by Smart Scan.</summary>
    public static (ScanResult Result, IReadOnlyDictionary<string, OrphanGroup> Groups) Run(IProgress<ScanProgress>? progress, CancellationToken ct)
    {
        var s = AppServices.Current;
        var p = AppsPlatform.Current;
        progress?.Report(new ScanProgress(null, 0, 0, null, L.T("Reading installed programs…")));
        var inv = new AppInventory(p.Registry, p.Store).Read(ct);
        var keys = inv.Apps.Select(a => new AppKeys(a)).ToList();
        var families = inv.Packages?.Select(x => x.FamilyName).ToHashSet(StringComparer.OrdinalIgnoreCase);
        IReadOnlySet<string> running;
        try { running = s.Processes.Running(); } catch { running = new HashSet<string>(); }
        var scan = new OrphanScanner(s.Env, s.Sizer, p.Shortcuts).Scan(keys, families, running, progress, ct);

        var broken = OrphanScanner.BrokenEntries(inv.Apps, path => FileProbe.Exists(path) != false);
        var groups = new Dictionary<string, OrphanGroup>(scan.Groups);
        var items = scan.Result.Items.ToList();
        if (broken.Count > 0)
        {
            items.AddRange(broken);
            groups[OrphanScanner.BrokenEntriesKey] = new OrphanGroup(OrphanScanner.BrokenEntriesKey, L.T("Broken uninstall entries"),
                L.T("Listed in Settings as installed, but the uninstaller is gone. Open them in Uninstaller and use Force removal to clear the entry with its files, registry keys, services and tasks."), false);
        }
        var inaccessible = scan.Result.Inaccessible.ToList();
        if (inv.StoreProblem != null) inaccessible.Add(L.F("Store apps ({0})", inv.StoreProblem.TrimEnd('.')));
        return (scan.Result with { Items = items, Inaccessible = inaccessible }, groups);
    }

    public void LoadScan(ScanResult result, IReadOnlyDictionary<string, OrphanGroup> groups)
    {
        _groups = groups;
        LoadResult(result);
        OnScanned(result);
    }

    protected override string GroupKeyOf(ScanItem item) => item.CategoryId;

    protected override (string Name, string Description, string Glyph) GroupInfo(string key, ScanItem sample)
    {
        if (_groups.TryGetValue(key, out var g))
            return (g.Name, g.Description, key == OrphanScanner.BrokenEntriesKey ? Icons.Warning : g.High ? Icons.Leftovers : Icons.Folder);
        return (sample.DisplayName, "", Icons.Folder);
    }

    /// <summary>High-confidence groups first, then by size; broken entries last.</summary>
    protected override IEnumerable<ReviewGroup> OrderGroups(IEnumerable<ReviewGroup> groups) =>
        groups.OrderBy(g => g.Key == OrphanScanner.BrokenEntriesKey)
              .ThenByDescending(g => _groups.TryGetValue(g.Key, out var o) && o.High)
              .ThenByDescending(g => g.Size);

    protected override RemovalScope ScopeFor(IReadOnlyList<ScanItem> items) => LeftoverScope.For(items, S.Env);

    protected override string? ProtectedReasonOf(ScanItem item)
    {
        if (item.CategoryId == OrphanScanner.BrokenEntriesKey) return L.T("A registry entry. Use Force removal in Uninstaller, which backs it up first.");
        var check = S.Policy.Check(item.Path, LeftoverScope.For([item], S.Env));
        return check.Allowed ? null : check.Reason ?? L.T("Protected location");
    }

    protected override void OnScanned(ScanResult result)
    {
        var removable = result.Items.Where(i => i.CategoryId != OrphanScanner.BrokenEntriesKey).ToList();
        S.Badges.Set(ModuleId, removable.Count == 0 ? null : Fmt.Bytes(removable.Sum(i => i.SizeBytes)));
        Scanned?.Invoke(result);
    }
}

/// <summary>App Leftovers as a Smart Scan area. Never offers safe items: matching is a guess.</summary>
public sealed class LeftoversSmartScan : ISmartScanSource
{
    public string ModuleId => "leftovers";
    public int Order => 35;

    public Task<SmartScanFinding?> ScanAsync(IProgress<ScanProgress>? progress, CancellationToken ct) => Task.Run(() =>
    {
        var (result, groups) = LeftoversViewModel.Run(progress, ct);
        Ui.Post(() => LeftoversViewModel.Shared.LoadScan(result, groups));
        var items = result.Items.Where(i => i.CategoryId != OrphanScanner.BrokenEntriesKey).ToList();
        var apps = items.Select(i => i.CategoryId).Distinct().Count();
        var high = groups.Values.Count(g => g.High);
        var bytes = items.Sum(i => i.SizeBytes);
        var summary = items.Count == 0 ? L.T("No leftovers found.")
            : high > 0 ? L.F("{0} from {1}, {2} with strong evidence. Review before removing.", Fmt.Bytes(bytes), Fmt.Count(apps, "removed program"), high)
            : L.F("{0} from {1}. Review before removing.", Fmt.Bytes(bytes), Fmt.Count(apps, "removed program"));
        return (SmartScanFinding?)new SmartScanFinding(ModuleId, "App Leftovers", summary, bytes, items.Count, [], NeedsAttention: high > 0);
    }, ct);
}
