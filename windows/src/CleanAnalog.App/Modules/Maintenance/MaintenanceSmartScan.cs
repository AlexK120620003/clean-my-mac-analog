using System.IO;
using CleanAnalog.App.Modules.Common;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Maintenance;
using CleanAnalog.Core.Models;

namespace CleanAnalog.App.Modules.Maintenance;

public sealed record MaintenanceAdvice(IReadOnlySet<MaintenanceTaskId> Recommended, int? RestorePoints, string Summary, DateTimeOffset At);

/// <summary>
/// Maintenance as a Smart Scan area: recommends tasks only when the system disk is tight.
/// Nothing here is a "safe action": maintenance tasks always run from their own screen with a confirmation.
/// </summary>
public sealed class MaintenanceSmartScan : ISmartScanSource
{
    public string ModuleId => "maintenance";
    public int Order => 80;

    public static MaintenanceAdvice? LastAdvice { get; private set; }

    static AppServices S => AppServices.Current;

    public async Task<SmartScanFinding?> ScanAsync(IProgress<ScanProgress>? progress, CancellationToken ct)
    {
        var advice = await AdviseAsync(ct);
        Ui.Post(() => MaintenanceViewModel.Shared.ApplyAdvice(advice));
        return new SmartScanFinding(ModuleId, "Maintenance", advice.Summary, 0, advice.Recommended.Count, [],
            NeedsAttention: advice.Recommended.Count > 0);
    }

    /// <summary>Reads free space and, when the disk is tight, the number of restore points (read-only).</summary>
    public static async Task<MaintenanceAdvice> AdviseAsync(CancellationToken ct)
    {
        long? free = null, total = null;
        int? points = null;
        var drive = MaintenanceViewModel.Context().SystemDrive;
        if (S.IsDemo)
        {
            free = 61_800_000_000; total = 511_000_000_000; points = 4;
        }
        else
        {
            try
            {
                var d = new DriveInfo(drive + ":\\");
                free = d.AvailableFreeSpace; total = d.TotalSize;
            }
            catch { }
            if (free is { } f && total is { } t && t > 0 && (double)f / t < MaintenanceAdvisor.TightFreeFraction)
                points = await CountRestorePointsAsync(drive, ct);
        }
        var rec = MaintenanceAdvisor.Recommend(free, total, points);
        var advice = new MaintenanceAdvice(rec, points, MaintenanceAdvisor.Summary(rec, points), DateTimeOffset.Now);
        LastAdvice = advice;
        return advice;
    }

    /// <summary>"vssadmin list shadows" only reads. Without administrator rights it answers with an error, which gives null.</summary>
    static async Task<int?> CountRestorePointsAsync(char drive, CancellationToken ct)
    {
        try
        {
            var exe = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "vssadmin.exe");
            var r = await S.Commands.RunAsync(exe, ["list", "shadows", $"/for={drive}:"], TimeSpan.FromSeconds(20), ct);
            return r.Ok ? ShadowCopyParser.Count(r.StdOut, drive) : null;
        }
        catch { return null; }
    }
}
