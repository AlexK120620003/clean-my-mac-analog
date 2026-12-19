using System.Globalization;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Localization;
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
        // Whole sentences per day: in Russian the word for "every" follows the day's gender.
        return s.Frequency == ScheduleFrequency.Daily
            ? L.F("Every day at {0}", time)
            : L.F($"Every {CultureInfo.InvariantCulture.DateTimeFormat.GetDayName(s.Day)} at {{0}}", time);
    }

    /// <summary>"Next run Sunday, 10:00" for Settings and the tray footer. Null when the schedule is off.</summary>
    public static string? NextRunText(ScheduleSettings s, DateTime now)
    {
        if (!s.Enabled) return null;
        var next = NextRun(s, now);
        var time = next.ToString("HH", CultureInfo.InvariantCulture) + ":00";
        if (next.Date == now.Date) return L.F("Next cleanup today, {0}", time);
        if (next.Date == now.Date.AddDays(1)) return L.F("Next cleanup tomorrow, {0}", time);
        return L.F("Next cleanup {0}, {1}", L.Culture.DateTimeFormat.GetDayName(next.DayOfWeek), time);
    }
}

/// <summary>Text of the notification after a scheduled run.</summary>
public static class ScheduledCleanupSummary
{
    public static (string Title, string Body) Text(long bytes, int itemCount, bool dryRun, int failed)
    {
        if (itemCount == 0) return (L.T("Scheduled cleanup"), L.T("Nothing safe to clean this time."));
        var items = Fmt.Count(itemCount, "item");
        if (dryRun)
            return (L.T("Scheduled cleanup (dry run)"), L.F("{0} would be removed, about {1}. Nothing changed. Turn off dry run in Settings to clean for real.", items, Fmt.Bytes(bytes)));
        var failures = failed > 0 ? " " + L.F("{0} could not be removed.", failed) : "";
        return (L.T("Scheduled cleanup"), L.F("Removed {0}, about {1}.", items, Fmt.Bytes(bytes)) + failures);
    }
}
