using System.Globalization;
using CleanAnalog.Core.Localization;

namespace CleanAnalog.Core.Format;

/// <summary>Human formatting used across the UI, in the current UI language (see <see cref="L"/>).</summary>
public static class Fmt
{
    /// <summary>1.2 GB, 730 MB, 12 KB (1,2 ГБ in Russian). Decimal units, like Finder and the Mac app.</summary>
    public static string Bytes(long bytes)
    {
        if (bytes < 0) return "-" + Bytes(-bytes);
        var c = L.Culture;
        if (bytes < 1000) return L.IsRussian ? $"{bytes} Б" : bytes + " bytes";
        string[] units = L.IsRussian ? ["КБ", "МБ", "ГБ", "ТБ", "ПБ"] : ["KB", "MB", "GB", "TB", "PB"];
        double v = bytes;
        int u = -1;
        do { v /= 1000; u++; } while (v >= 1000 && u < units.Length - 1);
        var s = v >= 100 || u == 0 ? v.ToString("0", c) : v.ToString("0.#", c);
        return $"{s} {units[u]}";
    }

    /// <summary>"3 items" / "3 элемента". Russian forms come from the "nouns" table, keyed by the English singular.</summary>
    public static string Count(long n, string singular, string? plural = null) => L.Count(n, singular, plural);

    public static string Number(long n) => n.ToString("N0", L.Culture);

    /// <summary>"Today", "Yesterday", "3 days ago", "2 months ago", "1 year ago".</summary>
    public static string Relative(DateTimeOffset? date, DateTimeOffset? now = null)
    {
        if (date is not { } d) return "—";
        var n = now ?? DateTimeOffset.Now;
        var days = (n.Date - d.LocalDateTime.Date).TotalDays;
        if (days < 1) return L.T("Today");
        if (days < 2) return L.T("Yesterday");
        if (days < 30) return Ago((int)days, "day");
        if (days < 365) { var m = (int)(days / 30.4); return Ago(Math.Max(1, m), "month"); }
        var y = (int)(days / 365.25);
        return Ago(Math.Max(1, y), "year");
    }

    /// <summary>"just now", "5 min ago", "2 h ago", "yesterday", "3 days ago".</summary>
    public static string Ago(DateTimeOffset? date, DateTimeOffset? now = null)
    {
        if (date is not { } d) return L.T("never");
        var span = (now ?? DateTimeOffset.Now) - d;
        if (span.TotalSeconds < 45) return L.T("just now");
        if (span.TotalMinutes < 60) return L.F("{0} min ago", (int)Math.Max(1, span.TotalMinutes));
        if (span.TotalHours < 24) return L.F("{0} h ago", (int)span.TotalHours);
        if (span.TotalDays < 2) return L.T("yesterday");
        return Ago((int)span.TotalDays, "day");
    }

    /// <summary>"3 days ago" / "3 дня назад".</summary>
    static string Ago(int n, string unit) => L.IsRussian ? L.Count(n, unit) + " назад" : $"{n} {unit}{(n == 1 ? "" : "s")} ago";

    public static string Percent(double fraction) => (fraction * 100).ToString("0", L.Culture) + "%";

    /// <summary>Short date in the UI language: "12 Sep 2026" / "12 сент. 2026".</summary>
    public static string Date(DateTimeOffset date) => date.LocalDateTime.ToString(L.IsRussian ? "d MMM yyyy" : "d MMM yyyy", L.Culture);
}
