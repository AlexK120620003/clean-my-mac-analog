using CleanAnalog.Core.DiskHistory;
using CleanAnalog.Core.DiskMap;
using CleanAnalog.Core.FileSystem;
using CleanAnalog.Core.Journal;
using CleanAnalog.Core.Paths;

namespace CleanAnalog.Core.Tests;

public class DiskHistoryTests
{
    const long GB = 1_000_000_000;
    static readonly PathEnvironment Env = PathEnvironment.Demo(@"C:\demo");
    static string Home => Env.UserProfile;
    static readonly DateTimeOffset Now = new(2026, 12, 10, 12, 0, 0, TimeSpan.Zero);

    static DiskSample Folders(DateTimeOffset date, long free, params (string Rel, long Bytes)[] sizes)
    {
        var d = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);
        foreach (var (rel, bytes) in sizes) d[rel == "" ? Home : Path.Combine(Home, rel)] = bytes;
        return new DiskSample { Date = date, Free = free, Total = 500 * GB, Folders = d, Roots = [Home], Source = "walk" };
    }

    static DiskSample FreeOnly(DateTimeOffset date, long free) => new() { Date = date, Free = free, Total = 500 * GB };

    [Fact]
    public void RowsThatReadAlikeGetTheirFolderOrDirection()
    {
        var local = Path.Combine(Home, "AppData", "Local");
        var roaming = Path.Combine(Home, "AppData", "Roaming");
        var chromeCache = Path.Combine(local, "Google", "Chrome", "User Data", "Default", "Cache");
        var edgeCache = Path.Combine(local, "Microsoft", "Edge", "User Data", "Default", "Cache");
        var rows = new List<DiskChange>
        {
            new("a", local, DiskHistoryNames.Name(local, Env), 3 * GB, DiskChangeKind.Merged),
            new("b", roaming, DiskHistoryNames.Name(roaming, Env), -2 * GB, DiskChangeKind.Merged),
            new("c", chromeCache, "Cache", GB, DiskChangeKind.Item),
            new("d", edgeCache, "Cache", GB, DiskChangeKind.Item),
            new("e", Path.Combine(Home, "Videos"), "Videos", 2 * GB, DiskChangeKind.Item),
            new("f", Path.Combine(Home, "Videos"), "Videos", -GB, DiskChangeKind.Merged),
            new("#small", "", "Many small changes", GB, DiskChangeKind.Merged),
        };
        Assert.Equal("App data", rows[0].Name);
        Assert.Equal("App data", rows[1].Name);
        var names = DiskHistoryAnalysis.UniqueNames(rows, Env).Select(r => r.Name).ToList();
        Assert.Equal(["App data (Local)", "App data (Roaming)", "Cache (Chrome)", "Cache (Edge)", "Videos, grew", "Videos, shrank", "Many small changes"], names);
        Assert.Equal(names.Count, names.Distinct().Count());
    }

    [Fact]
    public void FolderCheckPolicy()
    {
        var last = Folders(Now.AddHours(-5), 100 * GB, ("", 10 * GB));
        Assert.False(DiskHistoryPolicy.NeedsFolderCheck(last, 100 * GB, false, Now));                 // too soon
        Assert.True(DiskHistoryPolicy.NeedsFolderCheck(last, 97 * GB, false, Now));                   // dropped 3 GB on mains
        Assert.False(DiskHistoryPolicy.NeedsFolderCheck(last, 97 * GB, true, Now));                   // ...but not on battery
        Assert.True(DiskHistoryPolicy.NeedsFolderCheck(last, 94 * GB, true, Now));                    // 6 GB: even on battery
        Assert.False(DiskHistoryPolicy.NeedsFolderCheck(last with { Date = Now.AddMinutes(-30) }, 50 * GB, false, Now)); // never within an hour
        Assert.True(DiskHistoryPolicy.NeedsFolderCheck(last with { Date = Now.AddHours(-21) }, 100 * GB, false, Now));
        Assert.True(DiskHistoryPolicy.NeedsFolderCheck(null, 1, false, Now));
        Assert.True(DiskHistoryPolicy.NeedsFreeSample(Now.AddMinutes(-61), Now));
        Assert.False(DiskHistoryPolicy.NeedsFreeSample(Now.AddMinutes(-20), Now));
    }

    [Fact]
    public void PruneKeepsRecentAndThinsOld()
    {
        var samples = new List<DiskSample>();
        for (int h = 0; h < 24 * 40; h++) samples.Add(FreeOnly(Now.AddHours(-h), 100 * GB));
        samples.Add(FreeOnly(Now.AddDays(-800), 1));
        var kept = DiskHistoryPolicy.Prune(samples, Now);
        Assert.All(kept, s => Assert.True(s.Date >= Now.AddDays(-730)));
        Assert.Equal(samples.Count(s => s.Date >= Now.AddDays(-14)), kept.Count(s => s.Date >= Now.AddDays(-14)));
        var old = kept.Where(s => s.Date < Now.AddDays(-14)).GroupBy(s => s.Date.LocalDateTime.Date);
        Assert.All(old, g => Assert.Single(g));
    }

    [Fact]
    public void CompareAttributesGrowthToTheFolderThatExplainsIt()
    {
        var a = Folders(Now.AddDays(-1), 100 * GB, ("", 50 * GB), ("AppData", 20 * GB), (@"AppData\Local", 20 * GB),
            (@"AppData\Local\Docker", 10 * GB), ("Videos", 5 * GB));
        var b = Folders(Now, 85 * GB, ("", 63 * GB), ("AppData", 30 * GB), (@"AppData\Local", 30 * GB),
            (@"AppData\Local\Docker", 20 * GB), ("Videos", 8 * GB));
        var c = DiskHistoryAnalysis.Compare(a, b, Env)!;
        Assert.Equal(15 * GB, c.FreeLost);
        Assert.Equal(2 * GB, c.Unexplained);  // 15 lost, 13 measured
        var docker = c.Changes.First();
        Assert.Equal("Docker", docker.Name);
        Assert.Equal(10 * GB, docker.Bytes);
        Assert.Contains(c.Changes, x => x.Name == "Videos" && x.Bytes == 3 * GB);
        Assert.Equal("Docker", c.Headline(losing: true));
        var rows = c.Rows(8, Env);
        Assert.Contains(rows, r => r.Kind == DiskChangeKind.Unexplained && r.Bytes == 2 * GB);
        Assert.Equal(c.FreeLost, rows.Sum(r => r.Bytes));
    }

    [Fact]
    public void MachineMadeFoldersAreReportedAboveAndNamesComeFromParents()
    {
        Assert.False(DiskHistoryNames.IsMeaningful(@"C:\x\Data"));
        Assert.False(DiskHistoryNames.IsMeaningful(@"C:\x\{0B1F2C3D-1111-2222-3333-444455556666}"));
        Assert.True(DiskHistoryNames.IsMeaningful(@"C:\x\Steam"));
        Assert.Equal("Chrome", DiskHistoryNames.Name(Path.Combine(Env.LocalAppData, "Google", "Chrome", "User Data"), Env));
        Assert.Equal("Windows component store", DiskHistoryNames.Name(@"C:\Windows\WinSxS", Env));
        Assert.Equal("User folder", DiskHistoryNames.Name(Home, Env));
    }

    [Fact]
    public void SmallChangesAreMergedNotListed()
    {
        var a = Folders(Now.AddDays(-1), 100 * GB, ("", 10 * GB), ("A", 1 * GB), ("B", 1 * GB));
        var b = Folders(Now, 99_900_000_000, ("", 10 * GB + 100_000_000), ("A", 1 * GB + 50_000_000), ("B", 1 * GB + 50_000_000));
        var c = DiskHistoryAnalysis.Compare(a, b, Env)!;
        Assert.DoesNotContain(c.Changes, x => x.Name is "A" or "B");
    }

    [Fact]
    public void TimelineFindsBigDaysAndPace()
    {
        var samples = new List<DiskSample>();
        for (int d = 10; d >= 0; d--)
        {
            long free = 100 * GB - (10 - d) * 200_000_000;
            if (d <= 3) free -= 6 * GB; // a big day three days ago
            var date = Now.AddDays(-d);
            samples.Add(Folders(date, free, ("", 400 * GB - free), ("Games", d <= 3 ? 6 * GB + 1 : 1)));
        }
        var cleanups = new[]
        {
            new OperationRecord { Module = "junk", Mode = "delete", Succeeded = 3, EstimatedBytes = 1, Date = Now.AddDays(-5) },
        };
        var t = DiskHistoryAnalysis.Timeline(samples, DiskHistoryPeriod.Week, null, cleanups, Env, Now)!;
        var ev = Assert.Single(t.Events);
        Assert.True(ev.FreeChange < -5 * GB);
        Assert.Equal("Games grew", ev.Title);
        Assert.True(t.LossPerDay > 0);
        Assert.NotNull(t.DaysUntilFull);
        Assert.StartsWith("At this pace C: is full in", t.PaceText("C:"));
        Assert.Contains(t.Feed, f => f.IsQuiet);
        Assert.Contains(t.Feed, f => f.Event == ev);
    }

    [Fact]
    public void RecentChecksShowWhatAFreshCheckFreed()
    {
        var a = Folders(Now.AddHours(-3), 80 * GB, ("", 100 * GB), ("Downloads", 20 * GB));
        var b = Folders(Now.AddHours(-1), 85 * GB, ("", 95 * GB), ("Downloads", 15 * GB));
        var b2 = b with { Date = Now.AddHours(-1).AddSeconds(50) }; // a minute later: same check
        var list = DiskHistoryAnalysis.RecentChecks([a, b, b2], Env, Now);
        var c = Assert.Single(list);
        Assert.Equal(-5 * GB, c.FreeLost);
        Assert.Contains(c.Changes, x => x.Name == "Downloads" && x.Bytes == -5 * GB);
    }

    [Fact]
    public void BackfillPutsNewFilesBackInTime()
    {
        var current = Folders(Now, 50 * GB, ("", 100 * GB), ("Downloads", 30 * GB));
        var born = new[]
        {
            new BornFile(Path.Combine(Home, "Downloads", "game.iso"), 10 * GB, Now.AddDays(-2).UtcDateTime),
            new BornFile(Path.Combine(Home, "Documents") + "\\*", 1 * GB, Now.AddDays(-5).UtcDateTime),
        };
        var cleanups = new[] { new OperationRecord { Module = "junk", Mode = "delete", Succeeded = 1, EstimatedBytes = 4 * GB, Date = Now.AddDays(-1), Paths = [Path.Combine(Home, "Downloads", "old.zip")] } };
        var samples = DiskHistoryBackfill.Samples(current, born, cleanups, Now.AddDays(-14), Now);
        Assert.All(samples, s => Assert.True(s.IsEstimated));
        var weekAgo = samples.First(s => s.Date < Now.AddDays(-6));
        // Before both files and the cleanup: 11 GB more free, but 4 GB less (the cleanup had not run yet).
        Assert.Equal(50 * GB + 11 * GB - 4 * GB, weekAgo.Free);
        Assert.Equal(30 * GB - 10 * GB + 4 * GB, weekAgo.Folders![Path.Combine(Home, "Downloads")]);
        var threeDaysAgo = samples.Last(s => s.Date < Now.AddDays(-2));
        Assert.Equal(50 * GB + 10 * GB - 4 * GB, threeDaysAgo.Free);
    }

    [Fact]
    public void StoreSkipsDamagedLines()
    {
        using var m = new TempMachine();
        var file = Path.Combine(m.Root, "h.jsonl");
        var store = new JsonlDiskHistoryStore(file);
        store.Append(FreeOnly(Now.AddHours(-2), 1));
        File.AppendAllText(file, "{ broken\n");
        store.Append(Folders(Now, 2, ("", 5)));
        var all = store.Load();
        Assert.Equal(2, all.Count);
        Assert.True(all[1].HasFolders);
        Assert.Equal(5, all[1].Folders![Home.ToUpperInvariant()]); // lookups ignore case
    }

    [Fact]
    public void FolderSizesFromATree()
    {
        using var m = new TempMachine();
        var root = Path.Combine(m.Root, "t");
        m.File(Path.Combine(root, "a", "b", "big.bin"), 3_000_000);
        m.File(Path.Combine(root, "small.bin"), 10_000);
        var tree = new DiskWalker(new AllocationEstimator(new RoundedAllocatedSize())).Walk(root).Tree;
        var sizes = FolderSizes.Collect(tree, minBytes: 1_000_000);
        Assert.Contains(root, sizes.Keys);
        Assert.Contains(Path.Combine(root, "a", "b"), sizes.Keys);
        Assert.Contains(Path.Combine(root, "a", "b", "big.bin"), sizes.Keys);
        Assert.DoesNotContain(Path.Combine(root, "small.bin"), sizes.Keys);
    }

    [Fact]
    public void DemoHistoryHasEventsAndAnalyses()
    {
        var samples = DiskHistoryDemo.Generate(Env, Now);
        var t = DiskHistoryAnalysis.Timeline(samples, DiskHistoryPeriod.Month, null, [], Env, Now)!;
        Assert.NotEmpty(t.Events);
        Assert.NotNull(t.Comparison);
        Assert.Contains(t.Events, e => e.Title.Contains("grew"));
    }
}
