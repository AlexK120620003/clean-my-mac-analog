using CleanAnalog.Core.Cloud;
using A = CleanAnalog.Core.Cloud.CloudAttributes;

namespace CleanAnalog.Core.Tests;

public class CloudAttributeTests
{
    [Theory]
    [InlineData(A.ReparsePoint | A.RecallOnDataAccess | A.Unpinned, 0, CloudFileState.OnlineOnly)]
    [InlineData(A.Offline, 0, CloudFileState.OnlineOnly)]
    [InlineData(A.ReparsePoint | A.Pinned, 4096, CloudFileState.Pinned)]
    [InlineData(A.ReparsePoint, 4096, CloudFileState.Downloaded)]
    [InlineData(A.ReparsePoint | A.Unpinned, 0, CloudFileState.OnlineOnly)]
    [InlineData(A.ReparsePoint | A.Unpinned, 4096, CloudFileState.Downloaded)]
    public void Classifies(uint attrs, long allocated, CloudFileState expected) => Assert.Equal(expected, A.Classify(attrs, allocated));

    [Fact]
    public void ProvidersWithoutPlaceholdersAreLocal() => Assert.Equal(CloudFileState.Local, A.Classify(0, 4096, providerUsesPlaceholders: false));

    [Fact]
    public void FreeUpClearsPinnedAndSetsUnpinned()
    {
        var after = A.FreeUpAttributes(A.ReparsePoint | A.Pinned | A.ReadOnly);
        Assert.False(A.Has(after, A.Pinned));
        Assert.True(A.Has(after, A.Unpinned));
        Assert.True(A.Has(after, A.ReadOnly));
        Assert.True(A.Has(after, A.ReparsePoint));
    }

    [Fact]
    public void UnpopulatedFolders()
    {
        Assert.True(A.IsUnpopulatedFolder(A.Directory | A.RecallOnOpen));
        Assert.False(A.IsUnpopulatedFolder(A.Directory));
        Assert.False(A.IsUnpopulatedFolder(A.RecallOnOpen));
    }

    [Theory]
    [InlineData("OneDrive!S-1-5-21-1-2-3-1001!Personal|abcdef", "OneDrive", "Personal")]
    [InlineData("OneDrive!S-1-5-21-1-2-3-1001!Business1|abc", "OneDrive", "Work or school")]
    [InlineData("GoogleDrive!S-1-5-21-1!user@gmail.com", "Google Drive", "user@gmail.com")]
    [InlineData("iCloudDrive!S-1-5-21-1!", "iCloud Drive", null)]
    [InlineData("Dropbox!S-1-5-21-1!Personal|1", "Dropbox", "Personal")]
    [InlineData("SomethingElse", "SomethingElse", null)]
    public void ParsesSyncRootIds(string key, string provider, string? account)
    {
        var (p, a) = CloudScanner.ParseSyncRootId(key);
        Assert.Equal(provider, p);
        Assert.Equal(account, a);
    }

    [Fact]
    public void DistinctDropsNestedDuplicates()
    {
        var roots = CloudScanner.Distinct([new CloudRoot("OneDrive", null, @"C:\Users\x\OneDrive"), new CloudRoot("OneDrive", "Personal", @"C:\Users\x\OneDrive\"), new CloudRoot("Dropbox", null, @"C:\Users\x\Dropbox"), new CloudRoot("X", null, "")]);
        Assert.Equal(["OneDrive", "Dropbox"], roots.Select(r => r.Provider));
    }
}

public class CloudScannerTests
{
    sealed class FakeFs(Dictionary<string, CloudEntry[]> dirs) : IVirtualCloudFileSystem
    {
        public IEnumerable<CloudEntry> List(string directory) =>
            dirs.TryGetValue(directory, out var e) ? e : throw new UnauthorizedAccessException(directory);
    }

    sealed class FakeActions(bool? inSync, uint after = A.Unpinned) : ICloudFileActions
    {
        public List<string> Freed { get; } = [];
        public string? FreeUp(string path) { Freed.Add(path); return null; }
        public uint? Attributes(string path) => after;
        public bool? IsInSync(string path) => inSync;
    }

    const long MB = 1_000_000;

    [Fact]
    public void MeasuresOnDeviceAndOnlineOnlyWithoutDescendingIntoUnlistedFolders()
    {
        var fs = new FakeFs(new()
        {
            [@"C:\OD"] =
            [
                new(@"C:\OD\Docs", true, A.Directory, 0, 0),
                new(@"C:\OD\Shared", true, A.Directory | A.RecallOnOpen, 0, 0),
                new(@"C:\OD\Locked", true, A.Directory, 0, 0),
                new(@"C:\OD\movie.mp4", false, A.ReparsePoint, 900 * MB, 900 * MB),
                new(@"C:\OD\pinned.mkv", false, A.ReparsePoint | A.Pinned, 300 * MB, 300 * MB),
            ],
            [@"C:\OD\Docs"] =
            [
                new(@"C:\OD\Docs\old.zip", false, A.ReparsePoint | A.RecallOnDataAccess | A.Unpinned, 2000 * MB, 0),
                new(@"C:\OD\Docs\small.txt", false, A.ReparsePoint, 1000, 4096),
            ],
        });
        var r = new CloudScanner(fs).Scan([new CloudRoot("OneDrive", "Personal", @"C:\OD")]);
        var s = Assert.Single(r.Providers);
        Assert.Equal(1200 * MB + 4096, s.OnDeviceBytes);
        Assert.Equal(3, s.OnDeviceFiles);
        Assert.Equal(2000 * MB, s.OnlineOnlyBytes);
        Assert.Equal(1, s.PinnedFiles);
        Assert.Equal(1, s.UnlistedFolders);
        Assert.Equal(1, s.UnreadableFolders);
        Assert.Equal([@"C:\OD\movie.mp4", @"C:\OD\pinned.mkv"], r.LargestDownloaded.Select(f => f.Path));
        Assert.Equal(CloudFileState.Pinned, r.LargestDownloaded[1].State);
    }

    [Fact]
    public void FreeUpRefusesUnsyncedAndUnknownFilesAndHonoursDryRun()
    {
        var file = new CloudFile(@"C:\OD\movie.mp4", "OneDrive", 900 * MB, CloudFileState.Downloaded);

        var unsynced = new FakeActions(false);
        Assert.False(CloudScanner.FreeUp(unsynced, file, dryRun: false).Ok);
        Assert.Empty(unsynced.Freed);

        var unknown = new FakeActions(null);
        Assert.False(CloudScanner.FreeUp(unknown, file, dryRun: false).Ok);
        Assert.Empty(unknown.Freed);

        var dry = new FakeActions(true);
        var d = CloudScanner.FreeUp(dry, file, dryRun: true);
        Assert.True(d.Ok);
        Assert.StartsWith("Dry run", d.Message);
        Assert.Empty(dry.Freed);

        var ok = new FakeActions(true);
        Assert.True(CloudScanner.FreeUp(ok, file, dryRun: false).Ok);
        Assert.Equal([file.Path], ok.Freed);

        var stillPinned = new FakeActions(true, A.Pinned);
        Assert.False(CloudScanner.FreeUp(stillPinned, file, dryRun: false).Ok);

        var local = new FakeActions(true);
        Assert.False(CloudScanner.FreeUp(local, file with { State = CloudFileState.Local }, dryRun: false).Ok);
        Assert.Empty(local.Freed);
    }
}
