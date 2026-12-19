using CleanAnalog.Core.Format;
using CleanAnalog.Core.Settings;

namespace CleanAnalog.Core.Health;

public enum HealthAlertKind { LowDisk, MemoryPressure, HighCpu, NewStartupItems, JunkBuildup }

public enum AlertSeverity { Info = 0, Warning = 1, Critical = 2 }

public sealed record HealthAlert(HealthAlertKind Kind, AlertSeverity Severity, string Title, string Detail)
{
    /// <summary>Screen a click on the alert (or its notification) opens.</summary>
    public string ModuleId => Kind switch
    {
        HealthAlertKind.LowDisk => "spaceMap",
        HealthAlertKind.MemoryPressure or HealthAlertKind.HighCpu => "monitor",
        HealthAlertKind.NewStartupItems => "startup",
        _ => "junk",
    };
}

public static class HealthAlertKinds
{
    public static string Title(this HealthAlertKind k) => k switch
    {
        HealthAlertKind.LowDisk => "Low disk space",
        HealthAlertKind.MemoryPressure => "High memory pressure",
        HealthAlertKind.HighCpu => "CPU busy for a long time",
        HealthAlertKind.NewStartupItems => "New or broken startup items",
        _ => "Junk piling up",
    };

    /// <summary>Minimum time between two notifications of the same kind, unless it gets worse.</summary>
    public static TimeSpan Cooldown(this HealthAlertKind k) => k switch
    {
        HealthAlertKind.LowDisk => TimeSpan.FromHours(12),
        HealthAlertKind.MemoryPressure or HealthAlertKind.HighCpu => TimeSpan.FromHours(3),
        HealthAlertKind.NewStartupItems => TimeSpan.FromHours(24),
        _ => TimeSpan.FromDays(3),
    };

    /// <summary>Kinds turned on in Settings > Notifications.</summary>
    public static IReadOnlySet<HealthAlertKind> Enabled(NotificationSettings n)
    {
        var set = new HashSet<HealthAlertKind>();
        if (n.LowDisk) set.Add(HealthAlertKind.LowDisk);
        if (n.MemoryPressure) set.Add(HealthAlertKind.MemoryPressure);
        if (n.CpuBusy) set.Add(HealthAlertKind.HighCpu);
        if (n.NewStartupItems) set.Add(HealthAlertKind.NewStartupItems);
        if (n.JunkBuildup) set.Add(HealthAlertKind.JunkBuildup);
        return set;
    }
}

/// <summary>Turns readings into the alerts that are true right now (tray "Alerts").</summary>
public static class HealthAlertRules
{
    public static IReadOnlyList<HealthAlert> Active(HealthInputs inputs, HealthThresholds? thresholds = null)
    {
        var t = thresholds ?? HealthThresholds.Standard;
        var alerts = new List<HealthAlert>();

        if (inputs.DiskFreeBytes is { } free && inputs.DiskTotalBytes is { } total && total > 0)
        {
            var level = DiskLevels.Of(free, total, t);
            if (level != DiskLevel.Ok)
                alerts.Add(new(HealthAlertKind.LowDisk, level == DiskLevel.Critical ? AlertSeverity.Critical : AlertSeverity.Warning,
                    level == DiskLevel.Critical ? (inputs.DiskName is { } n ? $"Drive {n} almost full" : "System disk almost full")
                        : (inputs.DiskName is { } n2 ? $"Low disk space on {n2}" : "Low disk space"), HealthText.DiskFree(free, total)));
        }

        if (inputs.MemoryPressure is { } p && p != MemoryPressure.Normal && inputs.PressureSustained >= t.PressureDuration)
            alerts.Add(new(HealthAlertKind.MemoryPressure, p == MemoryPressure.Critical ? AlertSeverity.Critical : AlertSeverity.Warning,
                p == MemoryPressure.Critical ? "Critical memory pressure" : "High memory pressure",
                $"For {DurationText.Short(inputs.PressureSustained)}. Closing heavy apps helps."));

        if (inputs.CpuSustained >= t.CpuDuration)
        {
            var load = inputs.CpuAverage is { } a ? $" at {(int)Math.Round(a * 100)}%" : "";
            alerts.Add(new(HealthAlertKind.HighCpu, AlertSeverity.Warning, "CPU busy for a long time",
                $"Above {(int)(t.HighCpu * 100)}% for {DurationText.Short(inputs.CpuSustained)}{load}"));
        }

        if (inputs.Scan is { } scan)
        {
            var ago = DurationText.Ago(scan.FinishedAt, inputs.Now);
            if (scan.Area("startup") is { NeedsAttention: true } s)
                alerts.Add(new(HealthAlertKind.NewStartupItems, AlertSeverity.Info, "Startup items to review", $"{s.Summary.TrimEnd('.')} · {ago}"));
            if (scan.SafeBytes >= t.JunkBytes)
                alerts.Add(new(HealthAlertKind.JunkBuildup, AlertSeverity.Info, $"{Fmt.Bytes(scan.SafeBytes)} of junk is safe to clean", $"Found by Smart Scan {ago}"));
        }

        return alerts.OrderByDescending(a => a.Severity).ToList();
    }
}

/// <summary>
/// Decides which active alerts become a notification: an alert is posted when it turns on or gets
/// more severe, but not more often than its kind's cooldown. Persist <see cref="LastNotified"/> so
/// a restart does not repeat notifications.
/// </summary>
public sealed class AlertGate
{
    readonly Dictionary<HealthAlertKind, DateTimeOffset> _last;
    Dictionary<HealthAlertKind, AlertSeverity> _previous = [];

    public AlertGate(IReadOnlyDictionary<HealthAlertKind, DateTimeOffset>? lastNotified = null)
    {
        _last = lastNotified?.ToDictionary(k => k.Key, k => k.Value) ?? [];
    }

    public IReadOnlyDictionary<HealthAlertKind, DateTimeOffset> LastNotified => _last;

    public IReadOnlyList<HealthAlert> ToNotify(IReadOnlyList<HealthAlert> active, IReadOnlySet<HealthAlertKind> enabled, DateTimeOffset now)
    {
        var result = new List<HealthAlert>();
        foreach (var alert in active)
        {
            if (!enabled.Contains(alert.Kind)) continue;
            var had = _previous.TryGetValue(alert.Kind, out var before);
            var worse = had && alert.Severity > before;
            if (had && !worse) continue;
            if (!worse && _last.TryGetValue(alert.Kind, out var last) && now - last < alert.Kind.Cooldown()) continue;
            _last[alert.Kind] = now;
            result.Add(alert);
        }
        _previous = active.ToDictionary(a => a.Kind, a => a.Severity);
        return result;
    }

    /// <summary>"lowDisk=2026-12-01T10:00:00+00:00;junkBuildup=..." for module state.</summary>
    public string Serialize() => string.Join(';', _last.Select(k => $"{k.Key}={k.Value:O}"));

    public static AlertGate Deserialize(string? text)
    {
        var map = new Dictionary<HealthAlertKind, DateTimeOffset>();
        foreach (var part in (text ?? "").Split(';', StringSplitOptions.RemoveEmptyEntries))
        {
            var kv = part.Split('=', 2);
            if (kv.Length == 2 && Enum.TryParse<HealthAlertKind>(kv[0], out var k)
                && DateTimeOffset.TryParse(kv[1], System.Globalization.CultureInfo.InvariantCulture, System.Globalization.DateTimeStyles.RoundtripKind, out var d)) map[k] = d;
        }
        return new AlertGate(map);
    }
}
