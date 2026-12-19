using System.Diagnostics;
using CleanAnalog.Core.DiskMap;
using CleanAnalog.Core.FileSystem;
using CleanAnalog.Platform.DiskMap;

namespace CleanAnalog.Core.Tests;

public class TreemapTests
{
    [Fact]
    public void AreasAreProportionalAndInsideBounds()
    {
        var sizes = new double[] { 60, 25, 10, 5 };
        var bounds = new TreeRect(0, 0, 400, 300);
        var rects = Treemap.Layout(sizes, bounds);
        var total = sizes.Sum();
        for (int i = 0; i < sizes.Length; i++)
        {
            Assert.Equal(bounds.Area * sizes[i] / total, rects[i].Area, 3);
            Assert.True(rects[i].X >= -0.001 && rects[i].Y >= -0.001);
            Assert.True(rects[i].X + rects[i].Width <= 400.001 && rects[i].Y + rects[i].Height <= 300.001);
        }
    }

    [Fact]
    public void BlocksDoNotOverlap()
    {
        var rnd = new Random(3);
        var sizes = Enumerable.Range(0, 40).Select(_ => rnd.NextDouble() * 100 + 1).ToArray();
        var rects = Treemap.Layout(sizes, new TreeRect(0, 0, 800, 500));
        for (int i = 0; i < rects.Length; i++)
            for (int j = i + 1; j < rects.Length; j++)
            {
                var a = rects[i]; var b = rects[j];
                var ox = Math.Min(a.X + a.Width, b.X + b.Width) - Math.Max(a.X, b.X);
                var oy = Math.Min(a.Y + a.Height, b.Y + b.Height) - Math.Max(a.Y, b.Y);
                Assert.False(ox > 0.01 && oy > 0.01, $"{i} overlaps {j}");
            }
        Assert.Equal(800 * 500, rects.Sum(r => r.Area), 1);
    }

    [Fact]
    public void SquarifiedKeepsBlocksNearSquare()
    {
        var rects = Treemap.Layout([1, 1, 1, 1], new TreeRect(0, 0, 200, 200));
        Assert.All(rects, r => Assert.InRange(r.Width / r.Height, 0.5, 2));
    }

    [Fact]
    public void ZeroSizesGetNothingAndOneItemFillsAll()
    {
        var rects = Treemap.Layout([0, 10, -1], new TreeRect(10, 20, 100, 50));
        Assert.Equal(0, rects[0].Area);
        Assert.Equal(0, rects[2].Area);
        Assert.Equal(new TreeRect(10, 20, 100, 50), rects[1]);
        Assert.Empty(Treemap.Layout([], new TreeRect(0, 0, 10, 10)));
    }
}

public class DiskWalkerTests
{
    static DiskWalker Walker() => new(new AllocationEstimator(new RoundedAllocatedSize(), 4096), new WindowsFileIdentity());

    [Fact]
    public void MergesSmallFilesAndSumsSizes()
    {
        using var m = new TempMachine();
        var root = Path.Combine(m.Root, "map");
        m.File(Path.Combine(root, "big.bin"), 600 * 1024);
        m.File(Path.Combine(root, "a.txt"), 1000);
        m.File(Path.Combine(root, "b.txt"), 5000);
        m.File(Path.Combine(root, "sub", "inner.bin"), 700 * 1024);
        var tree = Walker().Walk(root).Tree;

        Assert.Equal(4, tree.Root.Files);
        var small = Assert.Single(tree.Root.Children, c => c.Kind == DiskNodeKind.SmallFiles);
        Assert.Equal(2, small.Files);
        Assert.Equal(4096 + 8192, small.Size);
        Assert.Contains(tree.Root.Children, c => c.Kind == DiskNodeKind.File && c.Name == "big.bin");
        var sub = tree.Root.Find(Path.Combine(root, "sub"));
        Assert.NotNull(sub);
        Assert.Equal(tree.Root.Size, tree.Root.Children.Sum(c => c.Size));
        // Largest first.
        Assert.True(tree.Root.Children.Zip(tree.Root.Children.Skip(1)).All(p => p.First.Size >= p.Second.Size));
    }

    [Fact]
    public void PreviewDoesNotTakeOverNodes()
    {
        using var m = new TempMachine();
        var root = Path.Combine(m.Root, "map");
        m.File(Path.Combine(root, "one", "x.bin"), 700 * 1024);
        m.File(Path.Combine(root, "two", "y.bin"), 900 * 1024);
        var tree = Walker().Walk(root).Tree;
        var preview = DiskNode.Preview(root, tree.Root.Children);
        Assert.Equal(tree.Root.Size, preview.Size);
        Assert.Equal("two", preview.Children[0].Name);
        Assert.All(preview.Children, c => Assert.Same(tree.Root, c.Parent));
        // Removing a block shrinks the real tree.
        var before = tree.Root.Size;
        var one = tree.Root.Find(Path.Combine(root, "one"))!;
        Assert.True(one.Detach());
        Assert.Equal(before - one.Size, tree.Root.Size);
        Assert.Null(tree.Root.Find(Path.Combine(root, "one")));
    }

    [Fact]
    public void DoesNotFollowJunctions()
    {
        using var m = new TempMachine();
        var root = Path.Combine(m.Root, "map");
        var target = Path.Combine(m.Root, "elsewhere");
        m.File(Path.Combine(target, "huge.bin"), 900 * 1024);
        Directory.CreateDirectory(root);
        if (!Run("cmd.exe", $"/c mklink /J \"{Path.Combine(root, "link")}\" \"{target}\"")) return; // cannot create a junction here
        var tree = Walker().Walk(root).Tree;
        Assert.Equal(0, tree.Root.Size);
    }

    [Fact]
    public void CountsHardLinksOnce()
    {
        using var m = new TempMachine();
        var root = Path.Combine(m.Root, "map");
        var a = m.File(Path.Combine(root, "a.bin"), 800 * 1024);
        if (!Run("cmd.exe", $"/c mklink /H \"{Path.Combine(root, "b.bin")}\" \"{a}\"")) return;
        var tree = Walker().Walk(root).Tree;
        Assert.Equal(2, tree.Root.Files);
        Assert.Equal(800 * 1024, tree.Root.Size);
    }

    [Fact]
    public void CacheRoundTripsAndDetachShrinksParents()
    {
        using var m = new TempMachine();
        var root = Path.Combine(m.Root, "map");
        m.File(Path.Combine(root, "x", "one.bin"), 600 * 1024);
        m.File(Path.Combine(root, "y", "two.bin"), 1200 * 1024);
        var tree = Walker().Walk(root).Tree;
        var file = Path.Combine(m.Root, "cache.bin");
        tree.Save(file);
        var back = DiskTree.Load(file);
        Assert.NotNull(back);
        Assert.Equal(tree.TotalSize, back!.TotalSize);
        Assert.Equal(tree.Root.Children.Count, back.Root.Children.Count);

        var two = back.Root.Find(Path.Combine(root, "y", "two.bin"))!;
        var before = back.TotalSize;
        Assert.True(two.Detach());
        Assert.Equal(before - 1200 * 1024, back.TotalSize);
        Assert.Equal(0, back.Root.Find(Path.Combine(root, "y"))!.Size);
    }

    [Fact]
    public void CollectsFilesBornAfterAMoment()
    {
        using var m = new TempMachine();
        var root = Path.Combine(m.Root, "map");
        var old = m.File(Path.Combine(root, "old.bin"), 10_000);
        File.SetCreationTimeUtc(old, DateTime.UtcNow.AddDays(-30));
        m.File(Path.Combine(root, "new.bin"), 20_000);
        var r = Walker().Walk(root, new DiskWalkOptions { BornAfterUtc = DateTime.UtcNow.AddDays(-14) });
        var born = Assert.Single(r.Born);
        Assert.Equal(20_480, born.Bytes);
        Assert.EndsWith("\\*", born.Path);
    }

    static bool Run(string exe, string args)
    {
        try
        {
            using var p = Process.Start(new ProcessStartInfo(exe, args) { CreateNoWindow = true, UseShellExecute = false, RedirectStandardOutput = true, RedirectStandardError = true })!;
            p.WaitForExit(10_000);
            return p.ExitCode == 0;
        }
        catch { return false; }
    }
}
