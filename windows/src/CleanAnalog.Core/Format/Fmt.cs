using System.Globalization;

namespace CleanAnalog.Core.Format;

/// <summary>Human formatting used across the UI (English, like the Mac app).</summary>
public static class Fmt
{
    static readonly CultureInfo Inv = CultureInfo.InvariantCulture;

    /// <summary>1.2 GB, 730 MB, 12 KB. Decimal units, like Finder and the Mac app.</summary>
    public static string Bytes(long bytes)
    {
        if (bytes < 0) return "-" + Bytes(-bytes);
        if (bytes < 1000) return bytes + " bytes";
        string[] units = ["KB", "MB", "GB", "TB", "PB"];
        double v = bytes;
        int u = -1;
        do { v /= 1000; u++; } while (v >= 1000 && u < units.Length - 1);
        var s = v >= 100 || u == 0 ? v.ToString("0", Inv) : v.ToString("0.#", Inv);
        return $"{s} {units[u]}";
    }

    public static string Count(int n, string singular, string? plural = null) =>
        $"{n.ToString("N0", Inv)} {(n == 1 ? singular : plural ?? singular + "s")}";

    public static string Number(long n) => n.ToString("N0", Inv);

    /// <summary>"Today", "Yesterday", "3 days ago", "2 months ago", "1 year ago".</summary>
    public static string Relative(DateTimeOffset? date, DateTimeOffset? now = null)
    {
        if (date is not { } d) return "—";
        var n = now ?? DateTimeOffset.Now;
        var days = (n.Date - d.LocalDateTime.Date).TotalDays;
        if (days < 1) return "Today";
        if (days < 2) return "Yesterday";
        if (days < 30) return $"{(int)days} days ago";
        if (days < 365) { var m = (int)(days / 30.4); return m <= 1 ? "1 month ago" : $"{m} months ago"; }
        var y = (int)(days / 365.25);
        return y <= 1 ? "1 year ago" : $"{y} years ago";
    }

    /// <summary>"just now", "5 min ago", "2 h ago", "yesterday", "3 days ago".</summary>
    public static string Ago(DateTimeOffset? date, DateTimeOffset? now = null)
    {
        if (date is not { } d) return "never";
        var span = (now ?? DateTimeOffset.Now) - d;
        if (span.TotalSeconds < 45) return "just now";
        if (span.TotalMinutes < 60) return $"{(int)Math.Max(1, span.TotalMinutes)} min ago";
        if (span.TotalHours < 24) return $"{(int)span.TotalHours} h ago";
        if (span.TotalDays < 2) return "yesterday";
        return $"{(int)span.TotalDays} days ago";
    }

    public static string Percent(double fraction) => (fraction * 100).ToString("0", Inv) + "%";
}
