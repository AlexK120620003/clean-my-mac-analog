using System.Text.Json;
using System.Text.Json.Serialization;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Models;

namespace CleanAnalog.Core.SmartScan;

/// <summary>What one Smart Scan area found, in a form that can be saved (no item lists).</summary>
public sealed record SmartScanArea
{
    public required string ModuleId { get; init; }
    public required string Title { get; init; }
    public string Summary { get; init; } = "";
    public long Bytes { get; init; }
    public int Count { get; init; }
    /// <summary>What "Run safe actions" may clean in this area.</summary>
    public long SafeBytes { get; init; }
    public int SafeCount { get; init; }
    public bool NeedsAttention { get; init; }
    /// <summary>Set when the area's scan failed.</summary>
    public string? Error { get; init; }

    /// <summary>True when this area is worth a look (safe junk, or the module says so).</summary>
    [JsonIgnore] public bool WantsReview => Error == null && (SafeCount > 0 || NeedsAttention);

    /// <summary>Big value on the card: safe bytes if any, else total bytes, else a count.</summary>
    [JsonIgnore]
    public string ValueText
    {
        get
        {
            if (Error != null) return L.T("Failed");
            if (SafeBytes > 0) return Fmt.Bytes(SafeBytes);
            if (Bytes > 0) return Fmt.Bytes(Bytes);
            if (Count > 0) return Fmt.Count(Count, "item");
            return L.T(NeedsAttention ? "Review" : "All clear");
        }
    }
}

/// <summary>
/// Summary of the last finished Smart Scan (spec 4.1 item 3). Persisted so Overview and the tray
/// can say "Last scan yesterday: 4.2 GB safe to clean" after a restart.
/// </summary>
public sealed record SmartScanSnapshot
{
    public required DateTimeOffset StartedAt { get; init; }
    public required DateTimeOffset FinishedAt { get; init; }
    public IReadOnlyList<SmartScanArea> Areas { get; init; } = [];

    public SmartScanArea? Area(string moduleId) => Areas.FirstOrDefault(a => a.ModuleId == moduleId);

    public long SafeBytes => Areas.Where(a => a.Error == null).Sum(a => a.SafeBytes);
    public int SafeCount => Areas.Where(a => a.Error == null).Sum(a => a.SafeCount);

    /// <summary>Areas with something worth a look (badge, notification, headline).</summary>
    public int AttentionCount => Areas.Count(a => a.WantsReview);

    /// <summary>"4.2 GB safe to clean, 2 areas to review" or "Nothing to clean".</summary>
    public string Headline
    {
        get
        {
            // Areas that only have safe junk are covered by the first half of the sentence.
            var others = Areas.Count(a => a.Error == null && a.NeedsAttention && a.SafeCount == 0);
            var more = others > 0 ? L.F("{0} to review", Fmt.Count(others, "area")) : null;
            if (SafeBytes > 0) return more != null ? L.F("{0} safe to clean, {1}", Fmt.Bytes(SafeBytes), more) : L.F("{0} safe to clean", Fmt.Bytes(SafeBytes));
            return more != null ? char.ToUpper(more[0], L.Culture) + more[1..] : L.T("Nothing to clean");
        }
    }

    /// <summary>"Last scan yesterday: 4.2 GB safe to clean. Run it again to review the details."</summary>
    public string LastScanLine(DateTimeOffset now)
    {
        var when = Fmt.Ago(FinishedAt, now);
        var head = Headline;
        return L.F("Last scan {0}: {1}. Run it again to review the details.", when, char.ToLower(head[0], L.Culture) + head[1..]);
    }

    static readonly JsonSerializerOptions Json = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase };

    public string Serialize() => JsonSerializer.Serialize(this, Json);

    public static SmartScanSnapshot? Deserialize(string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return null;
        try { return JsonSerializer.Deserialize<SmartScanSnapshot>(text, Json); }
        catch { return null; }
    }
}

/// <summary>What "Run safe actions" removes, per module (spec 4.3).</summary>
public sealed record SafeActionPlan(IReadOnlyList<(string ModuleId, IReadOnlyList<ScanItem> Items)> Batches)
{
    public int Count => Batches.Sum(b => b.Items.Count);
    public long Bytes => Batches.Sum(b => b.Items.Sum(i => i.SizeBytes));
    public bool IsEmpty => Count == 0;

    /// <summary>Message of the confirmation dialog.</summary>
    public string ConfirmMessage(bool deleteRebuildablePermanently)
    {
        var destination = deleteRebuildablePermanently && Batches.Any(b => b.Items.Any(i => i.Mode == RemovalMode.Delete))
            ? L.T("Rebuildable caches are deleted, the rest goes to the Recycle Bin.")
            : L.T("Everything goes to the Recycle Bin.");
        return L.F("Cleans {0} of Safe junk. {1} Review and Caution items stay as they are.", Fmt.Bytes(Bytes), destination);
    }
}

public static class SafeActions
{
    /// <summary>Only Safe, pre-selected items that need no admin rights, each path once.</summary>
    public static IReadOnlyList<ScanItem> Filter(IEnumerable<ScanItem> items) =>
        items.Where(i => i.Risk == Risk.Safe && i.SelectedByDefault && !i.RequiresAdmin)
             .DistinctBy(i => i.Path, StringComparer.OrdinalIgnoreCase)
             .ToList();

    /// <summary>Builds the plan from each area's safe items. A path found by two areas is removed once, by the first.</summary>
    public static SafeActionPlan Plan(IEnumerable<(string ModuleId, IReadOnlyList<ScanItem>? SafeItems)> areas)
    {
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var batches = new List<(string, IReadOnlyList<ScanItem>)>();
        foreach (var (module, items) in areas)
        {
            if (items == null) continue;
            var list = Filter(items).Where(i => seen.Add(i.Path)).ToList();
            if (list.Count > 0) batches.Add((module, list));
        }
        return new SafeActionPlan(batches);
    }

    /// <summary>Area summary from a finding: safe bytes and count follow the same filter as the plan.</summary>
    public static SmartScanArea Summarize(string moduleId, string title, string summary, long bytes, int count,
        IReadOnlyList<ScanItem>? safeItems, bool needsAttention)
    {
        var safe = Filter(safeItems ?? []);
        return new SmartScanArea
        {
            ModuleId = moduleId, Title = title, Summary = summary, Bytes = bytes, Count = count,
            SafeBytes = safe.Sum(i => i.SizeBytes), SafeCount = safe.Count, NeedsAttention = needsAttention,
        };
    }
}
