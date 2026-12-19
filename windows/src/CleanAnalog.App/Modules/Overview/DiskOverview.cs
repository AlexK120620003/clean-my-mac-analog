using System.IO;
using System.Text.Json;
using CleanAnalog.App.Services;
using CleanAnalog.Core.SmartScan;

namespace CleanAnalog.App.Modules.Overview;

/// <summary>System volume facts for the Overview disk card.</summary>
public sealed record VolumeFacts(string Name, string FileSystem, long Total, long Free)
{
    public long Used => Math.Max(0, Total - Free);
    public double UsedFraction => Total > 0 ? (double)Used / Total : 0;
}

/// <summary>
/// The disk card's numbers (spec 4.1): volume capacity live, folder categories measured in the
/// background at most twice a day and cached (a full walk is too slow for a live card).
/// Demo mode shows a fixed, believable 512 GB laptop disk.
/// </summary>
public sealed class DiskOverview
{
    const string CacheKey = "overview.diskBreakdown";
    static readonly TimeSpan MaxAge = TimeSpan.FromHours(12);
    static AppServices S => AppServices.Current;

    sealed record Cache(DateTimeOffset At, List<DiskSlice> Slices);

    public static readonly (string Id, string Title, string Brush)[] Categories =
    [
        ("apps", "Applications", "Viz1"),
        ("dev", "Developer", "Viz2"),
        ("docs", "Documents", "Viz3"),
        ("downloads", "Downloads", "Viz4"),
        ("desktop", "Desktop", "Sun"),
        (DiskBreakdown.SystemId, "System and other", "Muted"),
        (DiskBreakdown.FreeId, "Free", "FillTrack"),
    ];

    public static VolumeFacts? Volume()
    {
        if (S.IsDemo) return new VolumeFacts(Core.Localization.L.T("Local Disk") + " (C:)", "NTFS", 511_000_000_000, 61_800_000_000);
        try
        {
            var root = Path.GetPathRoot(Environment.GetFolderPath(Environment.SpecialFolder.Windows)) ?? "C:\\";
            var d = new DriveInfo(root);
            var label = string.IsNullOrWhiteSpace(d.VolumeLabel) ? Core.Localization.L.T("Local Disk") : d.VolumeLabel;
            return new VolumeFacts($"{label} ({root.TrimEnd('\\')})", d.DriveFormat, d.TotalSize, d.AvailableFreeSpace);
        }
        catch { return null; }
    }

    /// <summary>Cached category sizes, or null when never measured.</summary>
    public static (DateTimeOffset At, IReadOnlyList<DiskSlice> Slices)? Cached()
    {
        if (S.IsDemo) return (DateTimeOffset.Now.AddHours(-3), DemoSlices);
        try
        {
            var c = JsonSerializer.Deserialize<Cache>(S.GetState(CacheKey) ?? "");
            return c == null ? null : (c.At, c.Slices);
        }
        catch { return null; }
    }

    public static bool IsStale => !S.IsDemo && (Cached() is not { } c || DateTimeOffset.Now - c.At > MaxAge);

    /// <summary>Sizes the category folders on the system drive (read-only, off the UI thread).</summary>
    public static Task<IReadOnlyList<DiskSlice>> MeasureAsync(CancellationToken ct) => Task.Run<IReadOnlyList<DiskSlice>>(() =>
    {
        var env = S.Env;
        var sysRoot = Path.GetPathRoot(env.Windows) ?? "C:\\";
        string[] Paths(string id) => id switch
        {
            "apps" => [env.ProgramFiles, env.ProgramFilesX86, Path.Combine(env.LocalAppData, "Programs")],
            "dev" => [Path.Combine(env.UserProfile, "source"), Path.Combine(env.UserProfile, ".nuget"), Path.Combine(env.UserProfile, ".gradle"),
                      Path.Combine(env.UserProfile, ".m2"), Path.Combine(env.UserProfile, ".cargo"), Path.Combine(env.UserProfile, ".rustup")],
            "docs" => [env.Documents],
            "downloads" => [env.Downloads],
            "desktop" => [env.Desktop],
            _ => [],
        };
        var result = new List<DiskSlice>();
        foreach (var (id, title, _) in Categories)
        {
            long bytes = 0;
            foreach (var p in Paths(id).Distinct(StringComparer.OrdinalIgnoreCase))
            {
                ct.ThrowIfCancellationRequested();
                if (!Directory.Exists(p) || !string.Equals(Path.GetPathRoot(p), sysRoot, StringComparison.OrdinalIgnoreCase)) continue;
                try { bytes += S.Sizer.Measure(p, ct).Bytes; } catch (OperationCanceledException) { throw; } catch { }
            }
            if (Paths(id).Length > 0) result.Add(new DiskSlice(id, title, bytes));
        }
        ct.ThrowIfCancellationRequested(); // the sizer stops quietly on cancel; never cache partial sums
        S.SetStateOnUi(CacheKey, JsonSerializer.Serialize(new Cache(DateTimeOffset.Now, result)));
        return result;
    }, ct);

    static readonly IReadOnlyList<DiskSlice> DemoSlices =
    [
        new("apps", "Applications", 58_400_000_000),
        new("dev", "Developer", 41_900_000_000),
        new("docs", "Documents", 23_600_000_000),
        new("downloads", "Downloads", 18_200_000_000),
        new("desktop", "Desktop", 3_100_000_000),
    ];
}

static class StateExtensions
{
    /// <summary>Settings are saved from the UI thread only.</summary>
    public static void SetStateOnUi(this AppServices s, string key, string value) => Ui.Post(() => s.SetState(key, value));
}
