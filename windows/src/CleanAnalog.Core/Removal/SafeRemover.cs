using CleanAnalog.Core.Format;
using CleanAnalog.Core.Journal;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Safety;

namespace CleanAnalog.Core.Removal;

public sealed record RemoveRequest
{
    public required string ModuleId { get; init; }
    public required RemovalScope Scope { get; init; }
    public bool DryRun { get; init; } = true;
    /// <summary>Settings: "Delete rebuildable caches permanently". Items whose rule says Delete go for good.</summary>
    public bool DeleteRebuildablePermanently { get; init; }
    /// <summary>Items already in a Recycle Bin are always deleted permanently.</summary>
    public bool ForcePermanent { get; init; }
    /// <summary>Optional title for the journal.</summary>
    public string? Title { get; init; }
}

public sealed record RemoveFailure(ScanItem Item, string Message);

public sealed record RemoveReport
{
    public required string ModuleId { get; init; }
    public bool DryRun { get; init; }
    public IReadOnlyList<ScanItem> Removed { get; init; } = [];
    public IReadOnlyList<RemoveFailure> Failed { get; init; } = [];
    public IReadOnlyList<ScanItem> SkippedAdmin { get; init; } = [];
    public IReadOnlyList<RecycledEntry> Trashed { get; init; } = [];
    public int PermanentCount { get; init; }
    public long EstimatedBytes { get; init; }
    public long? MeasuredBytes { get; init; }
    public RemovalScope? Scope { get; init; }
    /// <summary>Id of the journal record of this removal (History marks it undone after Undo).</summary>
    public string? OperationId { get; init; }

    /// <summary>Undo is possible only when everything removed went to the Recycle Bin.</summary>
    public bool CanUndo => !DryRun && Trashed.Count > 0 && PermanentCount == 0;
}

public sealed record RestoreReport(int Restored, int NotRestored);

/// <summary>
/// The only component that removes files. Every path is checked against <see cref="SafetyPolicy"/>,
/// admin items are skipped, dry run changes nothing, and every run is journaled.
/// </summary>
public sealed class SafeRemover
{
    readonly IRecycleBin _bin;
    readonly IFileDeleter _deleter;
    readonly IVolumeInfo _volume;
    readonly OperationJournal _journal;
    readonly Func<SafetyPolicy> _policy;

    public SafeRemover(IRecycleBin bin, IFileDeleter deleter, IVolumeInfo volume, OperationJournal journal, Func<SafetyPolicy> policy)
    {
        _bin = bin; _deleter = deleter; _volume = volume; _journal = journal; _policy = policy;
    }

    public IRecycleBin RecycleBin => _bin;

    public Task<RemoveReport> RemoveAsync(IReadOnlyList<ScanItem> items, RemoveRequest request, CancellationToken ct = default) =>
        Task.Run(() => Remove(items, request, ct), ct);

    public RemoveReport Remove(IReadOnlyList<ScanItem> items, RemoveRequest request, CancellationToken ct = default)
    {
        var policy = _policy();
        var removed = new List<ScanItem>();
        var failed = new List<RemoveFailure>();
        var skipped = new List<ScanItem>();
        var trashed = new List<RecycledEntry>();
        int permanent = 0;
        long estimated = 0;

        // Measure free space only when something is deleted for good: the bin lives on the same disk.
        var anyPermanent = items.Any(i => IsPermanent(i, request));
        var firstPath = items.FirstOrDefault()?.Path;
        long? freeBefore = !request.DryRun && anyPermanent && firstPath != null ? _volume.FreeBytes(firstPath) : null;

        foreach (var item in items)
        {
            if (ct.IsCancellationRequested) break;
            if (item.RequiresAdmin) { skipped.Add(item); continue; }

            var perm = IsPermanent(item, request);
            var decision = policy.Check(item.Path, request.Scope, perm);
            if (!decision.Allowed) { failed.Add(new(item, decision.Reason ?? "Not allowed")); continue; }

            bool exists = File.Exists(item.Path) || Directory.Exists(item.Path) || IsDanglingLink(item.Path);
            if (!exists) { failed.Add(new(item, "No longer exists")); continue; }

            if (item.ModifiedAtScan is { } scanned && !item.IsDirectory)
            {
                try
                {
                    var now = File.GetLastWriteTimeUtc(item.Path);
                    if (Math.Abs((now - scanned.UtcDateTime).TotalSeconds) > 2)
                    {
                        failed.Add(new(item, "Changed since the scan. Rescan and try again."));
                        continue;
                    }
                }
                catch { }
            }

            if (request.DryRun)
            {
                removed.Add(item);
                estimated += item.SizeBytes;
                continue;
            }

            try
            {
                if (perm)
                {
                    _deleter.DeletePermanently(item.Path);
                    permanent++;
                }
                else
                {
                    trashed.Add(_bin.Recycle(item.Path));
                }
                removed.Add(item);
                estimated += item.SizeBytes;
            }
            catch (UnauthorizedAccessException) { failed.Add(new(item, "Permission denied")); }
            catch (IOException ex) when (IsInUse(ex)) { failed.Add(new(item, "In use by another program")); }
            catch (Exception ex) { failed.Add(new(item, ex.Message)); }
        }

        long? measured = null;
        if (freeBefore is { } before && _volume.FreeBytes(firstPath!) is { } after) measured = Math.Max(0, after - before);

        var operationId = Guid.NewGuid().ToString("N");
        var report = new RemoveReport
        {
            OperationId = operationId,
            ModuleId = request.ModuleId,
            DryRun = request.DryRun,
            Removed = removed,
            Failed = failed,
            SkippedAdmin = skipped,
            Trashed = trashed,
            PermanentCount = permanent,
            EstimatedBytes = estimated,
            MeasuredBytes = measured,
            Scope = request.Scope,
        };

        _journal.Append(new OperationRecord
        {
            Id = operationId,
            Module = request.ModuleId,
            Mode = permanent > 0 ? "delete" : "trash",
            DryRun = request.DryRun,
            Succeeded = removed.Count,
            Failed = failed.Count,
            SkippedAdmin = skipped.Count,
            EstimatedBytes = estimated,
            MeasuredBytes = measured,
            Paths = removed.Select(r => r.Path).ToList(),
            Errors = failed.Select(f => new OperationError(f.Item.Path, f.Message)).ToList(),
            Title = request.Title,
        });
        return report;
    }

    /// <summary>Puts trashed items back. Each restore passes the same policy as the removal did.</summary>
    public RestoreReport Undo(RemoveReport report)
    {
        if (!report.CanUndo || report.Scope == null) return new RestoreReport(0, report.Trashed.Count);
        var policy = _policy();
        int ok = 0, bad = 0;
        foreach (var entry in report.Trashed)
        {
            if (!policy.Check(entry.OriginalPath, report.Scope).Allowed) { bad++; continue; }
            try { if (_bin.Restore(entry)) ok++; else bad++; }
            catch { bad++; }
        }
        _journal.Append(new OperationRecord
        {
            Module = report.ModuleId,
            Mode = "action",
            Succeeded = ok,
            Failed = bad,
            // The journal stays in English whatever the language (History translates it when shown).
            Title = $"Undo · restored {ok.ToString("N0", System.Globalization.CultureInfo.InvariantCulture)} {(ok == 1 ? "item" : "items")}",
            Paths = report.Trashed.Select(t => t.OriginalPath).ToList(),
        });
        return new RestoreReport(ok, bad);
    }

    static bool IsPermanent(ScanItem item, RemoveRequest req) =>
        req.ForcePermanent || (req.DeleteRebuildablePermanently && item.Mode == RemovalMode.Delete);

    static bool IsDanglingLink(string path)
    {
        try { return (File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0; }
        catch { return false; }
    }

    static bool IsInUse(IOException ex) => (ex.HResult & 0xFFFF) is 32 or 33; // sharing / lock violation
}
