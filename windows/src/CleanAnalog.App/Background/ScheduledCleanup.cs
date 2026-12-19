using CleanAnalog.App.Modules.Common;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Background;
using CleanAnalog.Core.Journal;
using CleanAnalog.Core.Removal;
using CleanAnalog.Core.Rules;
using CleanAnalog.Core.SmartScan;

namespace CleanAnalog.App.Background;

/// <summary>
/// The scheduled safe cleanup (spec 28.1): checks whether a run is due, scans System Junk through its
/// Smart Scan source, removes only what Smart Scan marks Safe (Safe, pre-selected, no admin) through
/// SafeRemover with Dry run, the Recycle Bin preference and Exclusions, journals and notifies.
/// </summary>
public static class ScheduledCleanup
{
    static AppServices S => AppServices.Current;

    public static async Task<string> RunAsync(bool force)
    {
        var settings = S.Settings;
        if (!force && !CleanupSchedule.IsDue(settings.Schedule, settings.Schedule.LastRun?.LocalDateTime, BackgroundServices.ScheduleEnabledAt, DateTime.Now))
            return "Not due.";

        var source = SmartScanSources.All().FirstOrDefault(s => s.ModuleId == "junk");
        if (source == null) return "No System Junk source.";

        using var cts = new CancellationTokenSource(TimeSpan.FromMinutes(20));
        var finding = await source.ScanAsync(null, cts.Token);
        var plan = SafeActions.Plan([("junk", finding?.SafeItems)]);
        var dry = settings.DryRun;
        int removed = 0, failed = 0;
        long bytes = 0;
        foreach (var (module, items) in plan.Batches)
        {
            var report = await S.Remover.RemoveAsync(items, new RemoveRequest
            {
                ModuleId = module,
                Scope = items.ScopeFromItems(),
                DryRun = dry,
                DeleteRebuildablePermanently = settings.DeleteRebuildablePermanently,
                Title = "Scheduled cleanup",
            }, cts.Token);
            removed += report.Removed.Count; failed += report.Failed.Count; bytes += report.EstimatedBytes;
        }
        if (plan.IsEmpty)
            S.Journal.Append(new OperationRecord { Module = "junk", Mode = "action", DryRun = dry, Title = "Scheduled cleanup · nothing safe to clean" });

        settings.Schedule.LastRun = DateTimeOffset.Now;
        S.SaveSettings();
        var (title, body) = ScheduledCleanupSummary.Text(bytes, removed, dry, failed);
        Notifier.Show(title, body, "history");
        return body;
    }
}
