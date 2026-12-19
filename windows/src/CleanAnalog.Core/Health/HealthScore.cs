using CleanAnalog.Core.Format;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.SmartScan;

namespace CleanAnalog.Core.Health;

/// <summary>Memory pressure as the tray and Monitor show it. Windows has no such number, so it is derived (see <see cref="MemoryPressureRules"/>).</summary>
public enum MemoryPressure { Normal, Warning, Critical }

/// <summary>Turns Windows memory readings into normal / warning / critical.</summary>
public static class MemoryPressureRules
{
    /// <param name="usedFraction">Physical memory in use, 0..1 (GlobalMemoryStatusEx dwMemoryLoad / 100).</param>
    /// <param name="commitFraction">Commit charge / commit limit, 0..1, or null when unknown.</param>
    public static MemoryPressure From(double usedFraction, double? commitFraction = null)
    {
        var commit = commitFraction ?? 0;
        if (usedFraction >= 0.95 || commit >= 0.95) return MemoryPressure.Critical;
        if (usedFraction >= 0.85 || commit >= 0.85) return MemoryPressure.Warning;
        return MemoryPressure.Normal;
    }

    /// <summary>"Normal", "Warning", "Critical" in the language of the moment (callers show it as is).</summary>
    public static string Label(this MemoryPressure p) => L.T(p switch
    {
        MemoryPressure.Normal => "Normal",
        MemoryPressure.Warning => "Warning",
        _ => "Critical",
    });
}

/// <summary>
/// Readings the health score and the alerts are computed from (spec 27.4). Everything is optional,
/// so a missing reading (no volume info, no Smart Scan yet) simply adds no penalty.
/// </summary>
public sealed record HealthInputs
{
    public long? DiskFreeBytes { get; init; }
    public long? DiskTotalBytes { get; init; }
    /// <summary>"D:" when the disk numbers are another drive's (the fullest one); null for the system drive.</summary>
    public string? DiskName { get; init; }
    public MemoryPressure? MemoryPressure { get; init; }
    /// <summary>How long memory pressure has been at least Warning, in seconds.</summary>
    public double PressureSustained { get; init; }
    /// <summary>Average CPU load over the recent window, 0..1.</summary>
    public double? CpuAverage { get; init; }
    /// <summary>How long CPU load has been above <see cref="HealthThresholds.HighCpu"/>, in seconds.</summary>
    public double CpuSustained { get; init; }
    public SmartScanSnapshot? Scan { get; init; }
    public DateTimeOffset Now { get; init; } = DateTimeOffset.Now;

    public double? DiskFreeFraction => DiskFreeBytes is { } f && DiskTotalBytes is { } t && t > 0 ? (double)f / t : null;
}

/// <summary>Limits shared by the score and the alerts, so "Low disk space" and the score agree.</summary>
public sealed record HealthThresholds
{
    public double LowDiskFraction { get; init; } = 0.10;
    public long LowDiskBytes { get; init; } = 15_000_000_000;
    public long CriticalDiskBytes { get; init; } = 5_000_000_000;
    public double CriticalDiskFraction { get; init; } = 0.02;
    public double FillingUpFraction { get; init; } = 0.20;
    public double PressureDuration { get; init; } = 120;
    public double HighCpu { get; init; } = 0.85;
    public double CpuDuration { get; init; } = 300;
    public long JunkBytes { get; init; } = 5_000_000_000;
    public TimeSpan ScanMaxAge { get; init; } = TimeSpan.FromDays(14);

    public static HealthThresholds Standard { get; } = new();
}

public enum DiskLevel { Ok, Low, Critical }

public static class DiskLevels
{
    public static DiskLevel Of(long freeBytes, long totalBytes, HealthThresholds? t = null)
    {
        t ??= HealthThresholds.Standard;
        var fraction = totalBytes > 0 ? (double)freeBytes / totalBytes : 1;
        if (freeBytes < t.CriticalDiskBytes || fraction < t.CriticalDiskFraction) return DiskLevel.Critical;
        if (freeBytes < t.LowDiskBytes || fraction < t.LowDiskFraction) return DiskLevel.Low;
        return DiskLevel.Ok;
    }
}

public enum HealthGrade { Good, Fair, Poor }

public sealed record HealthFactor(string Id, string Title, int Penalty);

/// <summary>
/// 0..100 score for the tray popup. Starts at 100 and takes points off per problem, so every
/// lost point is explained by a factor the user can act on.
/// </summary>
public sealed record HealthScore(int Value, IReadOnlyList<HealthFactor> Factors)
{
    public const string Caption = "Not a number Windows reports. The score starts at 100 and each problem below takes points off.";

    public HealthGrade Grade => Value >= 80 ? HealthGrade.Good : Value >= 60 ? HealthGrade.Fair : HealthGrade.Poor;

    public string Summary => Factors.Count == 0 ? "No problems found" : string.Join(", ", Factors.Select(f => $"{f.Title} (-{f.Penalty})"));

    public static HealthScore Compute(HealthInputs inputs, HealthThresholds? thresholds = null)
    {
        var t = thresholds ?? HealthThresholds.Standard;
        var factors = new List<HealthFactor>();

        if (inputs.DiskFreeBytes is { } free && inputs.DiskTotalBytes is { } total && total > 0)
        {
            switch (DiskLevels.Of(free, total, t))
            {
                case DiskLevel.Critical: factors.Add(new("disk", "Disk almost full", 35)); break;
                case DiskLevel.Low: factors.Add(new("disk", "Low disk space", 20)); break;
                default:
                    if ((double)free / total < t.FillingUpFraction) factors.Add(new("disk", "Disk filling up", 6));
                    break;
            }
        }

        if (inputs.PressureSustained >= t.PressureDuration)
        {
            if (inputs.MemoryPressure == Health.MemoryPressure.Critical) factors.Add(new("memory", "Critical memory pressure", 25));
            else if (inputs.MemoryPressure == Health.MemoryPressure.Warning) factors.Add(new("memory", "Memory pressure", 12));
        }

        if (inputs.CpuSustained >= t.CpuDuration) factors.Add(new("cpu", "CPU busy for a while", 10));

        if (inputs.Scan is { } scan)
        {
            var safe = scan.SafeBytes;
            if (safe >= 2 * t.JunkBytes) factors.Add(new("junk", "Lots of junk", 10));
            else if (safe >= t.JunkBytes) factors.Add(new("junk", "Junk to clean", 5));
            if (scan.Area("startup") is { NeedsAttention: true }) factors.Add(new("startup", "Startup items to review", 5));
            if (scan.Area("maintenance") is { NeedsAttention: true }) factors.Add(new("maintenance", "Maintenance recommended", 3));
            if (inputs.Now - scan.FinishedAt > t.ScanMaxAge) factors.Add(new("scan", "No Smart Scan in 2 weeks", 4));
        }

        var sorted = factors.OrderByDescending(f => f.Penalty).ToList();
        return new HealthScore(Math.Max(0, 100 - sorted.Sum(f => f.Penalty)), sorted);
    }
}

/// <summary>How long a condition has held without a break. Feed it one reading per sample.</summary>
public sealed class SustainTracker
{
    public DateTimeOffset? Since { get; private set; }

    /// <summary>Returns the seconds the condition has been true, 0 when it is false.</summary>
    public double Update(bool condition, DateTimeOffset at)
    {
        if (!condition) { Since = null; return 0; }
        Since ??= at;
        return (at - Since.Value).TotalSeconds;
    }

    public double Duration(DateTimeOffset at) => Since is { } s ? (at - s).TotalSeconds : 0;
}

/// <summary>"5 min", "2 h", "3 d" and "2 h ago" for alert details.</summary>
public static class DurationText
{
    public static string Short(double seconds)
    {
        var s = Math.Max(0, seconds);
        if (s < 90) return L.F("{0} s", (int)Math.Round(s));
        if (s < 90 * 60) return L.F("{0} min", (int)Math.Round(s / 60));
        if (s < 36 * 3600) return L.F("{0} h", (int)Math.Round(s / 3600));
        return L.F("{0} d", (int)Math.Round(s / 86400));
    }

    public static string Ago(DateTimeOffset date, DateTimeOffset now)
    {
        var s = (now - date).TotalSeconds;
        return s < 60 ? L.T("just now") : L.F("{0} ago", Short(s));
    }
}

public static class HealthText
{
    /// <summary>"Good", "Fair", "Poor" in the language of the moment (callers show it as is).</summary>
    public static string Label(this HealthGrade g) => L.T(g.ToString());

    /// <summary>"31 GB free, 6% of the disk".</summary>
    public static string DiskFree(long free, long total) =>
        L.F("{0} free, {1}% of the disk", Fmt.Bytes(free), (int)Math.Round(total > 0 ? (double)free / total * 100 : 0));
}
