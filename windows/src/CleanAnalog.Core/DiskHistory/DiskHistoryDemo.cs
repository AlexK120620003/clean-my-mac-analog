using CleanAnalog.Core.Paths;

namespace CleanAnalog.Core.DiskHistory;

/// <summary>Seven weeks of believable history for demo mode: a Docker image, a game install, a cleanup, downloads.</summary>
public static class DiskHistoryDemo
{
    const long GB = 1_000_000_000;

    public static List<DiskSample> Generate(PathEnvironment env, DateTimeOffset now)
    {
        var home = env.UserProfile;
        var docker = Path.Combine(env.LocalAppData, "Docker", "wsl", "disk", "docker_data.vhdx");
        var steam = Path.Combine(env.ProgramFilesX86, "Steam", "steamapps", "common", "Starfield");
        var npm = Path.Combine(env.LocalAppData, "npm-cache");
        var temp = env.Temp;
        var downloads = env.Downloads;
        var videos = env.Videos;
        var roots = new List<string> { home, env.ProgramFiles, env.ProgramFilesX86, env.ProgramData };

        // (days ago, path, change)
        var steps = new (double Ago, string Path, long Bytes)[]
        {
            (40, videos, 6 * GB),
            (31, npm, 2 * GB),
            (20.4, docker, 18 * GB),
            (12.6, steam, 35 * GB),
            (6.3, temp, -4 * GB),
            (6.3, npm, -3 * GB),
            (4.2, videos, 3 * GB),
            (1.5, downloads, 4_500_000_000),
            (0.2, downloads, -2 * GB),
        };
        var baseSizes = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase)
        {
            [docker] = 22 * GB, [steam] = 0, [npm] = 3 * GB, [temp] = 6 * GB, [downloads] = 9 * GB, [videos] = 41 * GB,
            [Path.Combine(env.Documents)] = 14 * GB, [Path.Combine(env.Pictures)] = 28 * GB,
            [env.ProgramFiles] = 31 * GB, [env.ProgramData] = 9 * GB,
        };
        // The fake data drive D: (see DemoDriveList): a film, a virtual machine, a cleanup.
        var dSteps = new (double Ago, long Bytes)[] { (25, -31_200_000_000), (9.5, -38 * GB), (3.1, 3_600_000_000) };
        const long dTotal = Drives.DemoDriveList.DataTotal;
        const long dStartFree = Drives.DemoDriveList.DataFree + 31_200_000_000 + 38 * GB - 3_600_000_000;
        // The same C: as Overview and the drive list show (DemoDriveList), ending at its free space.
        const long total = Drives.DemoDriveList.SystemTotal;
        long baseFree = Drives.DemoDriveList.SystemFree + steps.Sum(s => s.Bytes) + (long)(49 * 0.12 * GB);
        var rnd = new Random(7);

        var samples = new List<DiskSample>();
        var start = new DateTimeOffset(now.LocalDateTime.Date.AddDays(-49).AddHours(3));
        for (var t = start; t <= now; t = t.AddHours((now - t).TotalDays > 14 ? 24 : 1))
        {
            double ago = (now - t).TotalDays;
            long shift = 0;
            var sizes = new Dictionary<string, long>(baseSizes, StringComparer.OrdinalIgnoreCase);
            foreach (var s in steps.Where(s => s.Ago >= ago))
            {
                sizes[s.Path] = sizes.GetValueOrDefault(s.Path) + s.Bytes;
                shift += s.Bytes;
            }
            // Slow drift (caches, updates) and hourly jitter.
            long drift = (long)((49 - ago) * 0.12 * GB);
            long jitter = (long)(rnd.NextDouble() * 0.25 * GB);
            long free = baseFree - shift - drift - jitter;
            long dFree = dStartFree + dSteps.Where(s => s.Ago >= ago).Sum(s => s.Bytes) - (long)(rnd.NextDouble() * 0.05 * GB);
            var drives = new Dictionary<string, DriveReading>(StringComparer.OrdinalIgnoreCase) { ["D:"] = new(dFree, dTotal) };
            bool folderCheck = t.Hour == 3 || (now - t).TotalHours < 1;
            if (!folderCheck) { samples.Add(new DiskSample { Date = t, Free = free, Total = total, Drives = drives }); continue; }
            var folders = Expand(sizes, roots, env, drift);
            samples.Add(new DiskSample { Date = t, Free = free, Total = total, Folders = folders, Roots = roots, Source = "walk", Drives = drives });
        }
        // Land exactly on the free space the rest of the demo shows (Overview, the drive list).
        if (samples.Count > 0)
        {
            var off = Drives.DemoDriveList.SystemFree - samples[^1].Free;
            samples = samples.Select(s => s with { Free = s.Free + off }).ToList();
        }
        return samples;
    }

    /// <summary>Folder sizes for every ancestor of the listed paths, up to the roots.</summary>
    static Dictionary<string, long> Expand(Dictionary<string, long> leaves, List<string> roots, PathEnvironment env, long drift)
    {
        var outp = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);
        foreach (var r in roots) outp[r] = 0;
        var all = new Dictionary<string, long>(leaves, StringComparer.OrdinalIgnoreCase)
        {
            [Path.Combine(env.LocalAppData, "Microsoft")] = 4 * 1_000_000_000L + drift,
        };
        foreach (var (path, size) in all)
        {
            if (size <= 0) continue;
            for (var p = path; p != null; p = Path.GetDirectoryName(p))
            {
                outp[p] = outp.GetValueOrDefault(p) + size;
                if (roots.Any(r => PathUtil.PathEquals(r, p))) break;
            }
        }
        return outp.Where(kv => kv.Value >= FolderSizes.MinBytes || roots.Contains(kv.Key)).ToDictionary(kv => kv.Key, kv => Math.Max(kv.Value, 1), StringComparer.OrdinalIgnoreCase);
    }
}
