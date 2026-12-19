using System.Globalization;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Settings;

namespace CleanAnalog.Core.Background;

/// <summary>
/// When the scheduled safe cleanup runs (spec 28.1). A Task Scheduler task starts the app every
/// hour with --scheduled-cleanup and the app asks <see cref="IsDue"/>, so the user can change the day
/// and hour without re-registering anything, and a run missed while the PC slept happens later.
/// All times are local wall-clock times.
/// </summary>
public static class CleanupSchedule
{
    /// <summary>First scheduled time strictly after <paramref name="after"/>.</summary>
    public static DateTime NextRun(ScheduleSettings s, DateTime after)
    {
        var hour = Math.Clamp(s.Hour, 0, 23);
        var candidate = after.Date.AddHours(hour);
        if (s.Frequency == ScheduleFrequency.Daily)
            return candidate > after ? candidate : candidate.AddDays(1);
        int days = ((int)s.Day - (int)candidate.DayOfWeek + 7) % 7;
        candidate = candidate.AddDays(days);
        return candidate > after ? candidate : candidate.AddDays(7);
    }

    /// <summary>
    /// True when a scheduled time passed since the last run, or since the schedule was turned on,
    /// so turning it on never cleans right away.
    /// </summary>
    public static bool IsDue(ScheduleSettings s, DateTime? lastRun, DateTime enabledAt, DateTime now)
    {
        if (!s.Enabled) return false;
        var reference = lastRun is { } l && l > enabledAt ? l : enabledAt;
        return NextRun(s, reference) <= now;
    }

    /// <summary>"Every Sunday at 10:00" / "Every day at 10:00".</summary>
    public static string Describe(ScheduleSettings s)
    {
        var time = $"{Math.Clamp(s.Hour, 0, 23):00}:00";
        return s.Frequency == ScheduleFrequency.Daily
            ? $"Every day at {time}"
            : $"Every {CultureInfo.InvariantCulture.DateTimeFormat.GetDayName(s.Day)} at {time}";
    }

    /// <summary>"Next run Sunday, 10:00" for Settings and the tray footer. Null when the schedule is off.</summary>
    public static string? NextRunText(ScheduleSettings s, DateTime now)
    {
        if (!s.Enabled) return null;
        var next = NextRun(s, now);
        var day = next.Date == now.Date ? "today" : next.Date == now.Date.AddDays(1) ? "tomorrow"
            : CultureInfo.InvariantCulture.DateTimeFormat.GetDayName(next.DayOfWeek);
        return $"Next cleanup {day}, {next:HH}:00";
    }
}

/// <summary>Text of the notification after a scheduled run.</summary>
public static class ScheduledCleanupSummary
{
    public static (string Title, string Body) Text(long bytes, int itemCount, bool dryRun, int failed)
    {
        if (itemCount == 0) return ("Scheduled cleanup", "Nothing safe to clean this time.");
        var items = Fmt.Count(itemCount, "item");
        if (dryRun)
            return ("Scheduled cleanup (dry run)", $"{items} would be removed, about {Fmt.Bytes(bytes)}. Nothing changed. Turn off dry run in Settings to clean for real.");
        var failures = failed > 0 ? $" {failed} could not be removed." : "";
        return ("Scheduled cleanup", $"Removed {items}, about {Fmt.Bytes(bytes)}.{failures}");
    }
}
