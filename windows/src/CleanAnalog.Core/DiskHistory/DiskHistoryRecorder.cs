using CleanAnalog.Core.DiskMap;
using CleanAnalog.Core.Journal;
using CleanAnalog.Core.Paths;

namespace CleanAnalog.Core.DiskHistory;

/// <summary>Free and total bytes of the volume that holds a path.</summary>
public interface IDiskSpace
{
    (long Free, long Total)? Query(string path);
}

public sealed class DriveInfoDiskSpace : IDiskSpace
{
    public (long Free, long Total)? Query(string path)
    {
        try
        {
            var root = Path.GetPathRoot(path);
            if (root == null) return null;
            var d = new DriveInfo(root);
            return (d.AvailableFreeSpace, d.TotalSize);
        }
        catch { return null; }
    }
}

/// <summary>Whether the PC runs on battery (or battery saver): folder checks then wait.</summary>
public interface IPowerSource
{
    bool OnBattery();
}

public sealed class AlwaysPluggedIn : IPowerSource
{
    public bool OnBattery() => false;
}

/// <summary>
/// Reconstructs the days before recording started from what is on the disk now: going back in
/// time, a file created later was not there yet, so free space was higher by its size and its
/// folders were smaller. Real cleanups from the journal are put back the same way. It cannot see
/// files deleted since (other than CleanAnalog cleanups) or files that grew in place; a replaced
/// file counts as new. The result is marked estimated.
/// </summary>
public static class DiskHistoryBackfill
{
    public const int Days = 14;

    public static List<DiskSample> Samples(DiskSample current, IEnumerable<BornFile> born, IEnumerable<OperationRecord> cleanups,
        DateTimeOffset start, DateTimeOffset until)
    {
        var outp = new List<DiskSample>();
        if (current.Folders is not { } folders) return outp;
        folders = new Dictionary<string, long>(folders, StringComparer.OrdinalIgnoreCase);
        List<string> Ancestors(string path)
        {
            var list = new List<string>();
            for (var p = path; !string.IsNullOrEmpty(p); p = Path.GetDirectoryName(p))
            {
                if (folders.ContainsKey(p)) list.Add(p);
                if (PathUtil.IsDriveRoot(p)) break;
            }
            return list;
        }
        var files = born.Where(b => b.Bytes > 0 && b.CreatedUtc >= start.UtcDateTime).Select(b => (b, Keys: Ancestors(b.Path))).ToList();
        var removals = cleanups.Where(r => DiskHistoryAnalysis.IsRealCleanup(r) && r.Date >= start)
            .Select(r => (r.Date, Bytes: DiskHistoryAnalysis.Freed(r), Keys: Ancestors(CommonFolder(r.Paths))))
            .Where(r => r.Bytes > 0).ToList();

        for (var day = start.LocalDateTime.Date; ; day = day.AddDays(1))
        {
            var boundary = new DateTimeOffset(day.AddDays(1)).AddSeconds(-1);
            if (boundary >= until) break;
            if (boundary < start) continue;
            var sizes = new Dictionary<string, long>(folders, StringComparer.OrdinalIgnoreCase);
            long free = current.Free;
            foreach (var (f, keys) in files)
            {
                if (f.CreatedUtc <= boundary.UtcDateTime) continue;
                free += f.Bytes;
                foreach (var k in keys) sizes[k] = sizes.GetValueOrDefault(k) - f.Bytes;
            }
            foreach (var r in removals)
            {
                if (r.Date <= boundary) continue;
                free -= r.Bytes;
                foreach (var k in r.Keys) sizes[k] = sizes.GetValueOrDefault(k) + r.Bytes;
            }
            outp.Add(new DiskSample
            {
                Date = boundary, Free = free, Total = current.Total,
                Folders = sizes.Where(kv => kv.Value > 0).ToDictionary(kv => kv.Key, kv => kv.Value, StringComparer.OrdinalIgnoreCase),
                Roots = current.Roots, Source = "fileDates", Estimated = true,
            });
        }
        return outp;
    }

    /// <summary>The deepest folder that holds every path.</summary>
    public static string CommonFolder(IReadOnlyList<string> paths)
    {
        var parts = paths.Select(p => (Path.GetDirectoryName(p) ?? "").Split('\\', StringSplitOptions.RemoveEmptyEntries)).ToList();
        if (parts.Count == 0) return "";
        var common = parts[0].ToList();
        foreach (var p in parts.Skip(1))
        {
            int i = 0;
            while (i < common.Count && i < p.Length && string.Equals(common[i], p[i], StringComparison.OrdinalIgnoreCase)) i++;
            common = common.Take(i).ToList();
        }
        if (common.Count == 0) return "";
        var joined = string.Join('\\', common);
        return common.Count == 1 && joined.EndsWith(':') ? joined + "\\" : joined;
    }
}

/// <summary>
/// Records Disk History: a free-space reading at most hourly, a folder check about once a day
/// (on mains power), sooner after a big drop. The first folder check also reconstructs the last
/// two weeks from file dates. Only one folder check runs at a time.
/// </summary>
public sealed class DiskHistoryRecorder
{
    readonly IDiskHistoryStore _store;
    readonly IDiskSpace _space;
    readonly IPowerSource _power;
    readonly DiskWalker _walker;
    readonly PathEnvironment _env;
    readonly Func<IReadOnlyList<string>> _exclusions;
    readonly Func<IEnumerable<OperationRecord>> _journal;
    readonly Func<DateTimeOffset> _now;
    readonly SemaphoreSlim _gate = new(1, 1);

    public DiskHistoryRecorder(IDiskHistoryStore store, IDiskSpace space, IPowerSource power, DiskWalker walker, PathEnvironment env,
        Func<IReadOnlyList<string>> exclusions, Func<IEnumerable<OperationRecord>> journal, Func<DateTimeOffset>? now = null)
    {
        _store = store; _space = space; _power = power; _walker = walker; _env = env;
        _exclusions = exclusions; _journal = journal; _now = now ?? (() => DateTimeOffset.Now);
    }

    public IDiskHistoryStore Store => _store;
    /// <summary>Switches the walking thread to background I/O priority (true) and back (false).</summary>
    public Action<bool>? BackgroundMode { get; set; }
    public bool IsChecking => _gate.CurrentCount == 0;
    /// <summary>
    /// Free and total bytes of the other fixed drives ("D:" → reading), stored with every sample so
    /// Disk History can show them too. Folder checks stay on the system drive and the user folder.
    /// </summary>
    public Func<IReadOnlyDictionary<string, DriveReading>>? OtherDrives { get; set; }

    Dictionary<string, DriveReading>? ReadOtherDrives()
    {
        if (OtherDrives == null) return null;
        try
        {
            var d = OtherDrives();
            return d.Count == 0 ? null : new Dictionary<string, DriveReading>(d, StringComparer.OrdinalIgnoreCase);
        }
        catch { return null; }
    }
    public event Action? Changed;

    /// <summary>A reading of the system drive now, not stored.</summary>
    public DiskSample? Live()
    {
        var q = _space.Query(_env.SystemDrive);
        return q is { } v ? new DiskSample { Date = _now(), Free = v.Free, Total = v.Total, Drives = ReadOtherDrives() } : null;
    }

    /// <summary>Called by the background timer. Returns true when something was recorded.</summary>
    public async Task<bool> TickAsync(CancellationToken ct = default)
    {
        var live = Live();
        if (live == null) return false;
        var samples = _store.Load();
        bool wrote = false;
        if (DiskHistoryPolicy.NeedsFolderCheck(samples.LastOrDefault(s => s.HasFolders && !s.IsEstimated), live.Free, _power.OnBattery(), live.Date))
        {
            await CheckFoldersAsync("walk", null, ct);
            return true;
        }
        if (DiskHistoryPolicy.NeedsFreeSample(samples.LastOrDefault()?.Date, live.Date))
        {
            _store.Append(live);
            wrote = true;
            Changed?.Invoke();
        }
        return wrote;
    }

    /// <summary>Walks the roots and stores a folder sample ("Check folders now", the daily check).</summary>
    public async Task<DiskSample?> CheckFoldersAsync(string source, IProgress<DiskWalkProgress>? progress, CancellationToken ct)
    {
        await _gate.WaitAsync(ct);
        try
        {
            return await Task.Run(() =>
            {
                bool lowPriority = source == "walk" && BackgroundMode != null;
                if (lowPriority) BackgroundMode!(true);
                try { return Check(source, progress, ct); }
                finally { if (lowPriority) BackgroundMode!(false); }
            }, ct);
        }
        finally
        {
            _gate.Release();
            Changed?.Invoke();
        }
    }

    DiskSample Check(string source, IProgress<DiskWalkProgress>? progress, CancellationToken ct)
    {
                var existing = _store.Load();
                bool backfill = !existing.Any(s => s.HasFolders);
                var now = _now();
                var bornAfter = now.AddDays(-DiskHistoryBackfill.Days);
                var trees = new List<DiskTree>();
                var born = new List<BornFile>();
                var excl = _exclusions();
                foreach (var root in FolderSizes.DefaultRoots(_env).Where(Directory.Exists))
                {
                    ct.ThrowIfCancellationRequested();
                    var r = _walker.Walk(root, new DiskWalkOptions
                    {
                        BornAfterUtc = backfill ? bornAfter.UtcDateTime : null,
                        SkipDirectory = p => excl.Any(x => PathUtil.IsSameOrInside(p, x)),
                        Parallelism = source == "walk" ? 1 : 3,
                    }, progress, ct);
                    trees.Add(r.Tree);
                    born.AddRange(r.Born);
                }
                var space = _space.Query(_env.SystemDrive) ?? (0, 0);
                var sample = FolderSizes.Sample(trees, space.Free, space.Total, _now(), source) with { Drives = ReadOtherDrives() };
                var all = existing.ToList();
                if (backfill)
                {
                    var first = existing.FirstOrDefault()?.Date ?? sample.Date;
                    all.AddRange(DiskHistoryBackfill.Samples(sample, born, _journal(), bornAfter, first < sample.Date ? first : sample.Date));
                }
                all.Add(sample);
                _store.ReplaceAll(DiskHistoryPolicy.Prune(all, _now()));
                return sample;
    }

    /// <summary>A Space Map scan of the user folder or the system drive also counts as a folder check.</summary>
    public void RecordTree(DiskTree tree, string source = "spaceMap")
    {
        bool usable = PathUtil.PathEquals(tree.RootPath, _env.UserProfile)
            || (PathUtil.IsDriveRoot(tree.RootPath) && PathUtil.PathEquals(Path.GetPathRoot(tree.RootPath) ?? "", Path.GetPathRoot(_env.SystemDrive) ?? _env.SystemDrive))
            || (_env.IsDemo && PathUtil.PathEquals(tree.RootPath, _env.SystemDrive));
        if (!usable) return;
        var space = _space.Query(_env.SystemDrive) ?? (0, 0);
        _store.Append(FolderSizes.Sample([tree], space.Free, space.Total, _now(), source) with { Drives = ReadOtherDrives() });
        Changed?.Invoke();
    }
}
