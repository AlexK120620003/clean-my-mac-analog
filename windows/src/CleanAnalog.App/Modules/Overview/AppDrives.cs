using CleanAnalog.App.Services;
using CleanAnalog.Core.Drives;
using CleanAnalog.Platform.Drives;

namespace CleanAnalog.App.Modules.Overview;

/// <summary>
/// The drives of this PC for Overview, Large Files, Disk History and the sidebar footer. The demo
/// machine gets a fake data drive D: (a sandbox folder, nothing real). Readings are cached for a
/// few seconds so the 10-second health sampler and several screens share one query.
/// </summary>
public static class AppDrives
{
    static readonly TimeSpan MaxAge = TimeSpan.FromSeconds(5);
    static readonly object Lock = new();
    static readonly IDriveList Real = new WindowsDriveList();
    static (bool Demo, DateTime At, IReadOnlyList<DriveEntry> Drives)? _cache;

    static AppServices S => AppServices.Current;

    /// <summary>Fake drives on the demo machine, the real ones otherwise.</summary>
    public static IDriveList Source => S.IsDemo ? new DemoDriveList(S.Env) : Real;

    /// <summary>Ready fixed drives, system drive first. Cheap: cached for a few seconds.</summary>
    public static IReadOnlyList<DriveEntry> Fixed(bool fresh = false)
    {
        var demo = S.IsDemo;
        lock (Lock)
        {
            if (!fresh && _cache is { } c && c.Demo == demo && DateTime.UtcNow - c.At < MaxAge) return c.Drives;
        }
        IReadOnlyList<DriveEntry> list;
        try { list = DriveFilter.Local(Source.List()); } catch { list = []; }
        lock (Lock) _cache = (demo, DateTime.UtcNow, list);
        return list;
    }

    /// <summary>The last reading without asking the drives again (empty before the first). For the UI thread.</summary>
    public static IReadOnlyList<DriveEntry> Last
    {
        get { lock (Lock) return _cache is { } c && c.Demo == S.IsDemo ? c.Drives : []; }
    }

    /// <summary>
    /// The drive health looks at: the fullest fixed drive, with the system drive's numbers taken from
    /// the sampler. Name is null when that is the system drive. Uses <see cref="Last"/> only.
    /// </summary>
    public static (string? Name, long Free, long Total)? ForHealth(long? systemFree, long? systemTotal)
    {
        bool hasSys = systemFree is { } && systemTotal is > 0;
        var drives = Last.Select(d => d.IsSystem && hasSys ? d with { Free = systemFree!.Value, Total = systemTotal!.Value } : d).ToList();
        if (hasSys && !drives.Any(d => d.IsSystem))
            drives.Insert(0, new DriveEntry { Name = "", Root = "", IsSystem = true, Free = systemFree!.Value, Total = systemTotal!.Value });
        if (DriveFilter.Fullest(drives) is not { } w) return hasSys ? (null, systemFree!.Value, systemTotal!.Value) : null;
        return (w.IsSystem ? null : w.Name, w.Free, w.Total);
    }

    public static DriveEntry? SystemDrive(bool fresh = false) => Fixed(fresh).FirstOrDefault(d => d.IsSystem) ?? Fixed().FirstOrDefault();
}
