using System.IO;
using CleanAnalog.App.Modules.Common;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Removal;

namespace CleanAnalog.App.Modules.AiClutter;

/// <summary>
/// A review screen whose rows can stand for several files (an Ollama model is a manifest plus
/// its blobs; "App cache" is several cache folders). On removal the parts replace their row, so
/// SafeRemover checks and journals every real path and Undo puts each one back.
/// </summary>
public abstract class PartsReviewViewModel : ReviewViewModel
{
    protected IReadOnlyDictionary<string, IReadOnlyList<ScanItem>> Parts { get; set; } = new Dictionary<string, IReadOnlyList<ScanItem>>();

    protected IReadOnlyList<ScanItem> ExpandParts(IEnumerable<ScanItem> rows) =>
        rows.SelectMany(r => Parts.TryGetValue(r.Id, out var p) ? p : [r]).ToList();

    /// <summary>Rows whose tool or browser is running cannot be selected.</summary>
    protected override string? ProtectedReasonOf(ScanItem item)
    {
        if (item.Tag is { } t && t.StartsWith("running", StringComparison.Ordinal))
        {
            var who = t.Length > 8 ? t[8..] : GroupNameOf(item);
            return L.F("Quit {0} first. Its files are in use while it runs.", who);
        }
        return null;
    }

    protected virtual string GroupNameOf(ScanItem item) => L.T("the app");

    protected override Task<IReadOnlyList<ScanItem>> HandleSpecialAsync(IReadOnlyList<ScanItem> items, bool dryRun) =>
        Task.FromResult(ExpandParts(items));

    /// <summary>The toast counts the rows the user confirmed, not the files behind them.</summary>
    protected override int RowsDone(IReadOnlyList<ScanItem> selected, RemoveReport report) => RowsWithFilesDone(selected, report);

    protected int RowsWithFilesDone(IReadOnlyList<ScanItem> selected, RemoveReport report)
    {
        var done = report.Removed.Select(i => i.Id).ToHashSet();
        return selected.Count(r => Parts.TryGetValue(r.Id, out var ps) ? ps.Any(p => done.Contains(p.Id)) : done.Contains(r.Id));
    }

    /// <summary>Removed parts take their row with them; rows partly removed are rescanned.</summary>
    protected override async Task AfterRemovalAsync(ISet<ScanItem> removed)
    {
        var gone = new HashSet<ScanItem>(removed);
        foreach (var g in Groups)
            foreach (var i in g.Items)
                if (Parts.TryGetValue(i.Item.Id, out var ps) && removed.Contains(i.Item) && !ps.All(p => removed.Contains(p) || !Exists(p.Path)))
                    gone.Remove(i.Item);
        await base.AfterRemovalAsync(gone);
    }

    static bool Exists(string p) => File.Exists(p) || Directory.Exists(p);
}

/// <summary>Writes demo files for one module once, even when the shared demo machine was seeded by an older build.</summary>
public static class DemoOnce
{
    public static void Ensure(PathEnvironment env, string key, Action<PathEnvironment> seed)
    {
        if (!env.IsDemo) return;
        var marker = Path.Combine(env.UserProfile, $".seed-{key}");
        lock (typeof(DemoOnce))
        {
            if (File.Exists(marker)) return;
            try { seed(env); File.WriteAllText(marker, "1"); } catch { }
        }
    }
}
