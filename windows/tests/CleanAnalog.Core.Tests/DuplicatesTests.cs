using CleanAnalog.Core.DiskMap;
using CleanAnalog.Core.Duplicates;
using CleanAnalog.Core.FileSystem;

namespace CleanAnalog.Core.Tests;

public class DuplicateFinderTests
{
    static string Write(string path, byte[] data, int ageDays = 0)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllBytes(path, data);
        if (ageDays > 0) File.SetLastWriteTimeUtc(path, DateTime.UtcNow.AddDays(-ageDays));
        return path;
    }

    static byte[] Bytes(int n, int seed)
    {
        var b = new byte[n];
        new Random(seed).NextBytes(b);
        return b;
    }

    static DuplicateFinderResult Find(TempMachine m, string root, long minBytes = 1)
    {
        var walker = new DuplicateWalker(m.Env, [], new AllocationEstimator(new RoundedAllocatedSize()));
        var (files, _) = walker.Walk(root, new DuplicateWalkOptions { MinBytes = minBytes }, null, default);
        return new DuplicateFinder().Find(files, _ => false);
    }

    [Fact]
    public void FindsIdenticalFilesAcrossThreeStages()
    {
        using var m = new TempMachine();
        var data = Bytes(200_000, 1);
        Write(Path.Combine(m.Env.Documents, "a.bin"), data);
        Write(Path.Combine(m.Env.Downloads, "a (1).bin"), data);
        // Same size, same first and last 16 KB, different middle: survives the partial stage, not the full one.
        var almost = (byte[])data.Clone();
        almost[100_000] ^= 0xFF;
        Write(Path.Combine(m.Env.Desktop, "almost.bin"), almost);
        // Same size, different content.
        Write(Path.Combine(m.Env.Desktop, "other.bin"), Bytes(200_000, 2));
        // Small identical files are hashed whole at once.
        Write(Path.Combine(m.Env.Documents, "s1.txt"), Bytes(5000, 3));
        Write(Path.Combine(m.Env.Desktop, "s2.txt"), Bytes(5000, 3));

        var r = Find(m, m.Env.UserProfile);
        Assert.Equal(2, r.Groups.Count);
        var big = r.Groups.Single(g => g.Length == 200_000);
        Assert.Equal(2, big.Files.Count);
        Assert.DoesNotContain(big.Files, f => f.Name == "almost.bin");
        Assert.Equal(big.Files.Sum(f => f.Allocated) - big.Files.Max(f => f.Allocated), big.WastedBytes);
    }

    [Fact]
    public void SkipsDependencyFoldersAndTinyFiles()
    {
        using var m = new TempMachine();
        var data = Bytes(150_000, 4);
        Write(Path.Combine(m.Env.Documents, "proj", "node_modules", "x.js"), data);
        Write(Path.Combine(m.Env.Documents, "proj", "lib", "x.js"), data);
        Write(Path.Combine(m.Env.Documents, "t1"), Bytes(100, 5));
        Write(Path.Combine(m.Env.Documents, "t2"), Bytes(100, 5));
        var r = Find(m, m.Env.UserProfile, minBytes: 100 * 1024);
        Assert.Empty(r.Groups);
    }

    [Fact]
    public void DetectsProjectFolders()
    {
        using var m = new TempMachine();
        var repo = Path.Combine(m.Env.Documents, "repo");
        Directory.CreateDirectory(Path.Combine(repo, ".git"));
        var f = Write(Path.Combine(repo, "src", "deep", "file.bin"), [1, 2, 3]);
        var loose = Write(Path.Combine(m.Env.Documents, "file.bin"), [1, 2, 3]);
        var d = new ProjectDetector(m.Env.UserProfile);
        Assert.True(d.IsInProject(f));
        Assert.False(d.IsInProject(loose));
    }
}

public class DuplicateSelectionTests
{
    static DuplicateFile F(string path, int ageDays = 0, bool project = false) =>
        new(path, 1000, 1000, new DateTime(2026, 1, 1, 0, 0, 0, DateTimeKind.Utc).AddDays(-ageDays), project);

    [Theory]
    [InlineData("report - Copy.pdf", true)]
    [InlineData("report - Copy (2).pdf", true)]
    [InlineData("report (1).pdf", true)]
    [InlineData("Copy of report.pdf", true)]
    [InlineData("report copy 2.pdf", true)]
    [InlineData("report copy.pdf", true)]
    [InlineData("report.pdf", false)]
    [InlineData("Holiday (2023).jpg", false)]
    [InlineData("copyright.txt", false)]
    public void LooksLikeCopy(string name, bool expected) => Assert.Equal(expected, DuplicateSelection.LooksLikeCopy(name));

    [Fact]
    public void SmartKeepsTheOriginalNotTheDownloadOrTheCopy()
    {
        using var m = new TempMachine();
        var original = F(Path.Combine(m.Env.Documents, "Taxes", "report.pdf"), ageDays: 1);
        var download = F(Path.Combine(m.Env.Downloads, "report.pdf"), ageDays: 30);
        var copy = F(Path.Combine(m.Env.Documents, "report - Copy.pdf"), ageDays: 40);
        var g = new DuplicateGroup("g", 1000, [download, copy, original]);
        Assert.Equal(2, DuplicateSelection.KeeperIndex(g, KeepRule.Smart, m.Env));
        Assert.Equal(2, DuplicateSelection.KeeperIndex(g, KeepRule.Newest, m.Env));
        Assert.Equal(1, DuplicateSelection.KeeperIndex(g, KeepRule.Oldest, m.Env));
        Assert.Equal(0, DuplicateSelection.KeeperIndex(g, KeepRule.InFolder(m.Env.Downloads), m.Env));
        // A folder with no copy falls back to smart.
        Assert.Equal(2, DuplicateSelection.KeeperIndex(g, KeepRule.InFolder(m.Env.Music), m.Env));
    }

    [Fact]
    public void SmartPrefersOlderThenShorterPath()
    {
        using var m = new TempMachine();
        var a = F(Path.Combine(m.Env.Documents, "a", "b", "x.bin"), ageDays: 5);
        var b = F(Path.Combine(m.Env.Documents, "x.bin"), ageDays: 5);
        var c = F(Path.Combine(m.Env.Documents, "z", "x.bin"), ageDays: 9);
        Assert.Equal(2, DuplicateSelection.KeeperIndex(new DuplicateGroup("g", 1000, [a, b, c]), KeepRule.Smart, m.Env));
        Assert.Equal(1, DuplicateSelection.KeeperIndex(new DuplicateGroup("g", 1000, [a, b]), KeepRule.Smart, m.Env));
    }

    [Fact]
    public void ProjectCopiesAreKeptAndNeverAutoSelected()
    {
        using var m = new TempMachine();
        var inRepo = F(Path.Combine(m.Env.Documents, "repo", "logo.png"), project: true);
        var loose = F(Path.Combine(m.Env.Documents, "logo.png"), ageDays: 100);
        var also = F(Path.Combine(m.Env.Documents, "repo2", "logo.png"), project: true);
        var g = new DuplicateGroup("g", 1000, [inRepo, loose, also]);
        var keeper = DuplicateSelection.KeeperIndex(g, KeepRule.Smart, m.Env);
        Assert.True(g.Files[keeper].InProject);
        var sel = DuplicateSelection.AutoSelect([g], KeepRule.Smart, m.Env, _ => true);
        Assert.Equal([loose.Path], sel);
    }

    [Fact]
    public void AutoSelectNeverTakesEveryCopyAndRespectsThePolicy()
    {
        using var m = new TempMachine();
        var a = F(Path.Combine(m.Env.Documents, "a.bin"));
        var b = F(Path.Combine(m.Env.Desktop, "a.bin"));
        var c = F(Path.Combine(m.Env.Downloads, "a.bin"));
        var g = new DuplicateGroup("g", 1000, [a, b, c]);
        var sel = DuplicateSelection.AutoSelect([g], KeepRule.Smart, m.Env, f => f != b);
        Assert.Single(sel);
        Assert.Contains(c.Path, sel);
        Assert.True(sel.Count < g.Files.Count);
    }

    [Fact]
    public void RemovalPlanChecksEveryGroupAgain()
    {
        using var m = new TempMachine();
        var a = F(Path.Combine(m.Env.Documents, "a.bin"));
        var b = F(Path.Combine(m.Env.Desktop, "a.bin"));
        var g = new DuplicateGroup("g", 1000, [a, b]);
        // Every copy selected: nothing removed.
        var all = DuplicateRemovalPlan.Make([g], new HashSet<string> { a.Path, b.Path }, m.Env, unchanged: _ => true);
        Assert.Empty(all.Items);
        Assert.Equal(2, all.Skipped.Count);
        // The kept copy changed: nothing removed.
        var keptChanged = DuplicateRemovalPlan.Make([g], new HashSet<string> { b.Path }, m.Env, unchanged: f => f != a);
        Assert.Empty(keptChanged.Items);
        // The selected copy changed: skipped.
        var selChanged = DuplicateRemovalPlan.Make([g], new HashSet<string> { b.Path }, m.Env, unchanged: f => f != b);
        Assert.Empty(selChanged.Items);
        Assert.Contains(selChanged.Skipped, s => s.Reason == "Changed since the scan");
        // Fine.
        var ok = DuplicateRemovalPlan.Make([g], new HashSet<string> { b.Path }, m.Env, unchanged: _ => true);
        var item = Assert.Single(ok.Items);
        Assert.Equal(b.Path, item.Path);
        Assert.StartsWith("Identical to ~", item.Reason);
    }

    [Fact]
    public void RemovalPlanSeesRealChangesOnDisk()
    {
        using var m = new TempMachine();
        var pa = m.File(Path.Combine(m.Env.Documents, "a.bin"), 2000);
        var pb = m.File(Path.Combine(m.Env.Desktop, "a.bin"), 2000);
        DuplicateFile Real(string p) { var fi = new FileInfo(p); return new DuplicateFile(p, 4096, fi.Length, fi.LastWriteTimeUtc, false); }
        var g = new DuplicateGroup("g", 2000, [Real(pa), Real(pb)]);
        File.WriteAllBytes(pb, new byte[2001]);
        var plan = DuplicateRemovalPlan.Make([g], new HashSet<string> { pb }, m.Env);
        Assert.Empty(plan.Items);
    }
}

public class SimilarPhotosTests
{
    static byte[] Gradient(int w, int h, Func<int, int, double> f)
    {
        var g = new byte[w * h];
        for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) g[y * w + x] = (byte)Math.Clamp(f(x, y), 0, 255);
        return g;
    }

    static PhotoSignature P(string name, UInt128 hash, long pixels = 12_000_000, double sharp = 100, int day = 0, bool shot = false) =>
        new(name, hash, sharp, pixels, new DateTime(2026, 5, 1).AddDays(day), new DateTime(2026, 5, 1), 3_000_000, 3_000_000, shot);

    [Fact]
    public void SameImageAtAnotherSizeHashesAlike()
    {
        Func<int, int, double> scene = (x, y) => 128 + 100 * Math.Sin(x / 6.0) * Math.Cos(y / 9.0);
        var big = Gradient(64, 48, scene);
        var small = Gradient(32, 24, (x, y) => scene(x * 2, y * 2));
        var other = Gradient(64, 48, (x, y) => 128 + 100 * Math.Cos(x / 3.0 + y / 4.0));
        var (h1, s1) = ImageHash.FromGray(big, 64, 48);
        var (h2, _) = ImageHash.FromGray(small, 32, 24);
        var (h3, _) = ImageHash.FromGray(other, 64, 48);
        Assert.True(ImageHash.Distance(h1, h2) <= 16, $"resized distance {ImageHash.Distance(h1, h2)}");
        Assert.True(ImageHash.Distance(h1, h3) > 24, $"different distance {ImageHash.Distance(h1, h3)}");
        Assert.True(s1 > 0);
        Assert.Equal(0, ImageHash.Distance(h1, h1));
    }

    [Fact]
    public void SharpnessIsHigherForDetail()
    {
        var flat = Gradient(32, 32, (x, y) => 120);
        var busy = Gradient(32, 32, (x, y) => (x + y) % 2 == 0 ? 20 : 230);
        Assert.True(ImageHash.Sharpness(busy, 32, 32) > ImageHash.Sharpness(flat, 32, 32));
    }

    [Fact]
    public void GroupsNearHashesAndKeepsChainsApart()
    {
        UInt128 baseHash = UInt128.One << 127;
        UInt128 Flip(UInt128 h, int from, int count) { for (int i = from; i < from + count; i++) h ^= UInt128.One << i; return h; }
        var a = P("a", baseHash, day: 0);
        var b = P("b", Flip(baseHash, 0, 10), day: 1);    // 10 from a
        var c = P("c", Flip(baseHash, 0, 30), day: 2);    // 30 from a, 20 from b
        var d = P("d", Flip(baseHash, 64, 60), day: 3);   // unrelated
        var groups = SimilarPhotoGrouper.Group([a, b, c, d], SimilarityLevel.Similar);
        var g = Assert.Single(groups);
        Assert.Equal(["a", "b"], g.Select(p => p.Path));
        // Loose allows 24 from the first, so c still does not join (30).
        Assert.Equal(2, SimilarPhotoGrouper.Group([a, b, c, d], SimilarityLevel.Loose).Single().Count);
    }

    [Fact]
    public void ScreenshotsUseAStricterLimit()
    {
        var top = UInt128.One << 127;
        var a = P("s1", top, shot: true);
        var b = P("s2", top | 0xFFF, shot: true); // 12 bits apart
        Assert.Empty(SimilarPhotoGrouper.Group([a, b], SimilarityLevel.Loose));
        Assert.Single(SimilarPhotoGrouper.Group([P("p1", top), P("p2", top | 0xFFF)], SimilarityLevel.Loose));
    }

    [Fact]
    public void BestIsNeverASmallExportThenTheSharpest()
    {
        var group = new List<PhotoSignature>
        {
            P("export", 0, pixels: 2_000_000, sharp: 500),
            P("blurry", 0, pixels: 12_000_000, sharp: 50),
            P("sharp", 0, pixels: 12_000_000, sharp: 120),
            P("almost", 0, pixels: 11_500_000, sharp: 115),
        };
        Assert.Equal(2, SimilarPhotoGrouper.BestIndex(group));
    }

    [Fact]
    public void ScreenshotNames()
    {
        Assert.True(ImageHash.LooksLikeScreenshot(@"C:\u\Pictures\Screenshots\Screenshot 2026-01-01 101010.png", null));
        Assert.True(ImageHash.LooksLikeScreenshot(@"C:\u\Pictures\x.png", null));
        Assert.False(ImageHash.LooksLikeScreenshot(@"C:\u\Pictures\IMG_0001.jpg", DateTime.Now));
    }
}
