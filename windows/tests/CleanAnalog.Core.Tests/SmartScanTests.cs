using CleanAnalog.Core.Models;
using CleanAnalog.Core.SmartScan;

namespace CleanAnalog.Core.Tests;

public class SmartScanAggregationTests
{
    static readonly DateTimeOffset Now = new(2026, 12, 19, 12, 0, 0, TimeSpan.Zero);

    static ScanItem Item(string path, long size, Risk risk = Risk.Safe, bool admin = false, bool? selected = null, string module = "junk",
        RemovalMode mode = RemovalMode.Trash) => new()
    {
        Path = path, SizeBytes = size, Risk = risk, RequiresAdmin = admin, SelectedByDefault = selected ?? risk == Risk.Safe, ModuleId = module, Mode = mode,
    };

    [Fact]
    public void SafeFilterKeepsOnlySafePreselectedNonAdmin()
    {
        var items = new[]
        {
            Item(@"C:\a", 10), Item(@"C:\b", 20, Risk.Review), Item(@"C:\c", 30, Risk.Caution),
            Item(@"C:\d", 40, admin: true), Item(@"C:\e", 50, selected: false), Item(@"C:\A", 60),
        };
        var safe = SafeActions.Filter(items);
        Assert.Equal([@"C:\a"], safe.Select(i => i.Path));   // C:\A is the same path
    }

    [Fact]
    public void PlanRemovesEachPathOnceAndSkipsEmptyAreas()
    {
        var plan = SafeActions.Plan(
        [
            ("junk", [Item(@"C:\x\cache", 1_000), Item(@"C:\x\log", 500)]),
            ("aiClutter", [Item(@"C:\x\cache", 1_000, module: "aiClutter"), Item(@"C:\y\model", 2_000, Risk.Review, module: "aiClutter")]),
            ("largeFiles", null),
        ]);
        Assert.Single(plan.Batches);
        Assert.Equal("junk", plan.Batches[0].ModuleId);
        Assert.Equal(2, plan.Count);
        Assert.Equal(1_500, plan.Bytes);
        Assert.False(plan.IsEmpty);
        Assert.True(SafeActions.Plan([]).IsEmpty);
    }

    [Fact]
    public void ConfirmTextSaysWhereThingsGo()
    {
        var plan = SafeActions.Plan([("junk", [Item(@"C:\a", 3_100_000_000, mode: RemovalMode.Delete)])]);
        Assert.Equal("Cleans 3.1 GB of Safe junk. Everything goes to the Recycle Bin. Review and Caution items stay as they are.", plan.ConfirmMessage(false));
        Assert.Contains("Rebuildable caches are deleted", plan.ConfirmMessage(true));
        var trashOnly = SafeActions.Plan([("junk", [Item(@"C:\a", 1)])]);
        Assert.Contains("Everything goes to the Recycle Bin", trashOnly.ConfirmMessage(true));
    }

    [Fact]
    public void HeadlineAndAttention()
    {
        var junk = SafeActions.Summarize("junk", "System Junk", "x", 5_000_000_000, 30, [Item(@"C:\a", 4_200_000_000), Item(@"C:\b", 1, Risk.Review)], false);
        Assert.Equal(4_200_000_000, junk.SafeBytes);
        Assert.Equal(1, junk.SafeCount);
        Assert.Equal("4.2 GB", junk.ValueText);

        var startup = new SmartScanArea { ModuleId = "startup", Title = "Startup Items", Count = 14, NeedsAttention = true };
        var large = new SmartScanArea { ModuleId = "largeFiles", Title = "Large & Old Files", Bytes = 9_000_000_000, Count = 12, NeedsAttention = true };
        var updates = new SmartScanArea { ModuleId = "updates", Title = "Updates" };
        var failed = new SmartScanArea { ModuleId = "cloud", Title = "Cloud", NeedsAttention = true, SafeBytes = 99, SafeCount = 1, Error = "boom" };

        var s = new SmartScanSnapshot { StartedAt = Now.AddMinutes(-1), FinishedAt = Now, Areas = [junk, startup, large, updates, failed] };
        Assert.Equal(3, s.AttentionCount);
        Assert.Equal(4_200_000_000, s.SafeBytes);   // the failed area does not count
        Assert.Equal("4.2 GB safe to clean, 2 areas to review", s.Headline);
        Assert.Equal("Last scan just now: 4.2 GB safe to clean, 2 areas to review. Run it again to review the details.", s.LastScanLine(Now.AddSeconds(5)));

        var calm = new SmartScanSnapshot { StartedAt = Now, FinishedAt = Now, Areas = [updates] };
        Assert.Equal("Nothing to clean", calm.Headline);
        var review = new SmartScanSnapshot { StartedAt = Now, FinishedAt = Now, Areas = [startup] };
        Assert.Equal("1 area to review", review.Headline);

        Assert.Equal("14 items", startup.ValueText);
        Assert.Equal("9 GB", large.ValueText);
        Assert.Equal("All clear", updates.ValueText);
        Assert.Equal("Failed", failed.ValueText);
    }

    [Fact]
    public void SnapshotRoundTrips()
    {
        var s = new SmartScanSnapshot
        {
            StartedAt = Now.AddMinutes(-2), FinishedAt = Now,
            Areas = [new SmartScanArea { ModuleId = "junk", Title = "System Junk", Summary = "Safe to clean.", Bytes = 10, Count = 2, SafeBytes = 5, SafeCount = 1 }],
        };
        var back = SmartScanSnapshot.Deserialize(s.Serialize());
        Assert.NotNull(back);
        Assert.Equal(s.FinishedAt, back!.FinishedAt);
        Assert.Equal(s.Areas[0], back.Areas[0]);
        Assert.Null(SmartScanSnapshot.Deserialize("{not json"));
        Assert.Null(SmartScanSnapshot.Deserialize(null));
    }

    [Fact]
    public void DiskBreakdownAlwaysAddsUpToTheDisk()
    {
        const long GB = 1_000_000_000;
        var fit = DiskBreakdown.Fit(500 * GB, 100 * GB, [new("apps", "Applications", 60 * GB), new("docs", "Documents", 40 * GB)]);
        Assert.Equal(500 * GB, fit.Sum(s => s.Bytes));
        Assert.Equal(300 * GB, fit.Single(s => s.Id == DiskBreakdown.SystemId).Bytes);

        // Old folder sizes larger than what is used now shrink proportionally.
        var shrunk = DiskBreakdown.Fit(100 * GB, 50 * GB, [new("a", "A", 60 * GB), new("b", "B", 40 * GB)]);
        Assert.Equal(30 * GB, shrunk.Single(s => s.Id == "a").Bytes);
        Assert.Equal(20 * GB, shrunk.Single(s => s.Id == "b").Bytes);
        Assert.Equal(0, shrunk.Single(s => s.Id == DiskBreakdown.SystemId).Bytes);
        Assert.Equal(100 * GB, shrunk.Sum(s => s.Bytes));
    }
}
