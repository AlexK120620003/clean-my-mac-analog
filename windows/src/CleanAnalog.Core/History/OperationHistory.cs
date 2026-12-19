using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using CleanAnalog.Core.Journal;
using CleanAnalog.Core.Localization;

namespace CleanAnalog.Core.History;

/// <summary>Mode filter for the History list.</summary>
public enum HistoryModeFilter { All, Trash, Deleted, Actions }

public sealed record HistoryFilter
{
    /// <summary>Module id, or null for all.</summary>
    public string? Module { get; init; }
    public bool IncludeDryRuns { get; init; } = true;
    public HistoryModeFilter Mode { get; init; } = HistoryModeFilter.All;
    /// <summary>Matches the title, the module and any path.</summary>
    public string? Text { get; init; }
}

public sealed record HistoryTotals(long ThisMonth, long AllTime, int Operations, int DryRuns, long DryRunBytes, IReadOnlyList<long> Weekly);

public enum HistoryStatusKind { Done, Skipped, Failed }
public sealed record HistoryStatus(HistoryStatusKind Kind, int Count)
{
    public string Text => Kind switch
    {
        HistoryStatusKind.Failed => L.F("{0} failed", Count),
        HistoryStatusKind.Skipped => L.F("{0} skipped", Count),
        _ => L.T("Done"),
    };
}

/// <summary>
/// Numbers and filters behind the History screen (spec 25), on top of the operation journal. Pure
/// functions, so they are unit-tested.
/// </summary>
public static class OperationHistory
{
    /// <summary>Gmail actions free mailbox space, not disk space: they never count as freed.</summary>
    public static bool CountsAsDiskSpace(OperationRecord r) => r.Module != "email";

    /// <summary>
    /// Bytes an operation freed (or will free once the Recycle Bin is emptied). Permanent deletes use the
    /// measured change of free space when it is positive, everything else the estimate.
    /// </summary>
    public static long FreedBytes(OperationRecord r)
    {
        if (!CountsAsDiskSpace(r)) return 0;
        if (r.Mode == "delete" && r.MeasuredBytes is > 0) return r.MeasuredBytes.Value;
        return r.EstimatedBytes;
    }

    /// <summary>Newest first, filtered.</summary>
    public static IReadOnlyList<OperationRecord> Filter(IEnumerable<OperationRecord> records, HistoryFilter f)
    {
        var text = f.Text?.Trim();
        return records
            .Where(r => f.Module == null || r.Module == f.Module)
            .Where(r => f.IncludeDryRuns || !r.DryRun)
            .Where(r => f.Mode switch
            {
                HistoryModeFilter.Trash => r.Mode == "trash",
                HistoryModeFilter.Deleted => r.Mode == "delete",
                HistoryModeFilter.Actions => r.Mode is not ("trash" or "delete"),
                _ => true,
            })
            .Where(r => string.IsNullOrEmpty(text)
                || (r.Title?.Contains(text, StringComparison.OrdinalIgnoreCase) ?? false)
                || r.Module.Contains(text, StringComparison.OrdinalIgnoreCase)
                || r.Paths.Any(p => p.Contains(text, StringComparison.OrdinalIgnoreCase)))
            .OrderByDescending(r => r.Date)
            .ToList();
    }

    /// <summary>Modules present in the log, in first-seen order of <paramref name="order"/> (then the rest alphabetically).</summary>
    public static IReadOnlyList<string> Modules(IEnumerable<OperationRecord> records, IReadOnlyList<string>? order = null)
    {
        var present = records.Select(r => r.Module).Distinct().ToHashSet();
        var ordered = (order ?? []).Where(present.Contains).ToList();
        ordered.AddRange(present.Except(ordered).OrderBy(m => m, StringComparer.Ordinal));
        return ordered;
    }

    public static HistoryTotals Totals(IEnumerable<OperationRecord> records, DateTimeOffset? now = null, int weeks = 8)
    {
        var at = now ?? DateTimeOffset.Now;
        var list = records.ToList();
        var real = list.Where(r => !r.DryRun).ToList();
        var dry = list.Where(r => r.DryRun).ToList();
        var local = at.ToLocalTime();
        long thisMonth = real.Where(r => { var d = r.Date.ToLocalTime(); return d.Year == local.Year && d.Month == local.Month; }).Sum(FreedBytes);
        var weekly = new List<long>();
        for (int w = weeks - 1; w >= 0; w--)
        {
            var end = at.AddDays(-7 * w);
            var start = end.AddDays(-7);
            // The current week includes "now" itself.
            weekly.Add(real.Where(r => r.Date > start && r.Date <= end).Sum(FreedBytes));
        }
        return new HistoryTotals(thisMonth, real.Sum(FreedBytes), real.Count, dry.Count,
            dry.Where(CountsAsDiskSpace).Sum(r => r.EstimatedBytes), weekly);
    }

    /// <summary>"Dry run", "Recycle Bin", "Deleted", "Gmail" or "Action".</summary>
    public static string Destination(OperationRecord r)
    {
        if (r.DryRun) return L.T("Dry run", "tag");
        if (r.Module == "email") return "Gmail";
        return L.T(r.Mode switch { "trash" => "Recycle Bin", "delete" => "Deleted", _ => "Action" });
    }

    /// <summary>Tooltip for the freed column.</summary>
    public static string FreedNote(OperationRecord r)
    {
        if (!CountsAsDiskSpace(r)) return L.T("Mailbox space in Gmail, not disk space on this PC");
        if (r.DryRun) return L.T("Would have freed about this much");
        if (r.Mode == "trash") return L.T("Moved to the Recycle Bin: the space comes back when the Recycle Bin is emptied");
        if (r.Mode == "delete" && r.MeasuredBytes is > 0) return L.T("Measured on the volume");
        return L.T("Estimated");
    }

    public static HistoryStatus Status(OperationRecord r)
    {
        if (r.Failed > 0) return new(HistoryStatusKind.Failed, r.Failed);
        if (r.SkippedAdmin > 0) return new(HistoryStatusKind.Skipped, r.SkippedAdmin);
        return new(HistoryStatusKind.Done, 0);
    }

    /// <summary>Undo from History is possible for real Recycle Bin operations that removed something.</summary>
    public static bool CanUndo(OperationRecord r) => !r.DryRun && r.Mode == "trash" && r.Succeeded > 0 && r.Paths.Count > 0 && CountsAsDiskSpace(r);
}

public enum HistoryExportFormat { JsonLines, Json, Csv }

/// <summary>Writes History as JSON Lines (same as the journal), a JSON array, or CSV.</summary>
public static class HistoryExport
{
    static readonly JsonSerializerOptions Line = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
        // Files and console output, never HTML: keep Cyrillic and other non-Latin paths readable instead of \uXXXX.
        Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
    };
    static readonly JsonSerializerOptions Indented = new(Line) { WriteIndented = true };

    public static HistoryExportFormat FormatFor(string path) => Path.GetExtension(path).ToLowerInvariant() switch
    {
        ".csv" => HistoryExportFormat.Csv,
        ".json" => HistoryExportFormat.Json,
        _ => HistoryExportFormat.JsonLines,
    };

    public static string Render(IEnumerable<OperationRecord> records, HistoryExportFormat format) => format switch
    {
        HistoryExportFormat.Json => JsonSerializer.Serialize(records.ToList(), Indented),
        HistoryExportFormat.Csv => Csv(records),
        _ => string.Concat(records.Select(r => JsonSerializer.Serialize(r, Line) + "\n")),
    };

    public static void Write(string path, IEnumerable<OperationRecord> records) =>
        File.WriteAllText(path, Render(records, FormatFor(path)), new UTF8Encoding(false));

    public static readonly string[] CsvColumns =
        ["date", "module", "title", "mode", "dryRun", "succeeded", "failed", "skippedAdmin", "estimatedBytes", "measuredBytes", "paths", "errors"];

    static string Csv(IEnumerable<OperationRecord> records)
    {
        var sb = new StringBuilder();
        sb.Append(string.Join(',', CsvColumns)).Append("\r\n");
        foreach (var r in records)
        {
            string[] cells =
            [
                r.Date.ToString("O", CultureInfo.InvariantCulture), r.Module, r.Title ?? "", r.Mode, r.DryRun ? "true" : "false",
                r.Succeeded.ToString(CultureInfo.InvariantCulture), r.Failed.ToString(CultureInfo.InvariantCulture),
                r.SkippedAdmin.ToString(CultureInfo.InvariantCulture), r.EstimatedBytes.ToString(CultureInfo.InvariantCulture),
                r.MeasuredBytes?.ToString(CultureInfo.InvariantCulture) ?? "",
                string.Join("; ", r.Paths), string.Join("; ", r.Errors.Select(e => $"{e.Path}: {e.Message}")),
            ];
            sb.Append(string.Join(',', cells.Select(Escape))).Append("\r\n");
        }
        return sb.ToString();
    }

    /// <summary>RFC 4180 quoting; a leading = + - @ is prefixed with ' so spreadsheets never run it as a formula.</summary>
    public static string Escape(string s)
    {
        if (s.Length > 0 && s[0] is '=' or '+' or '-' or '@') s = "'" + s;
        return s.IndexOfAny([',', '"', '\n', '\r']) >= 0 ? "\"" + s.Replace("\"", "\"\"") + "\"" : s;
    }
}
