namespace CleanAnalog.Core.Settings;

/// <summary>What Settings > Permissions shows about this PC. Read-only.</summary>
public interface ISystemStatus
{
    /// <summary>The app runs with administrator rights (it normally should not).</summary>
    bool IsElevated { get; }
    /// <summary>False when Windows has app notifications turned off; null when unknown.</summary>
    bool? NotificationsAllowed { get; }
}

public sealed record FixedSystemStatus(bool IsElevated, bool? NotificationsAllowed) : ISystemStatus;

/// <summary>When the scheduled safe cleanup runs next (spec 28.1). Pure, for the "Next run" line.</summary>
public static class SchedulePlanner
{
    public static DateTime? NextRun(ScheduleSettings s, DateTime now)
    {
        if (!s.Enabled) return null;
        var hour = Math.Clamp(s.Hour, 0, 23);
        var today = now.Date.AddHours(hour);
        if (s.Frequency == ScheduleFrequency.Daily) return today > now ? today : today.AddDays(1);
        int days = ((int)s.Day - (int)now.DayOfWeek + 7) % 7;
        var candidate = now.Date.AddDays(days).AddHours(hour);
        return candidate > now ? candidate : candidate.AddDays(7);
    }
}
