using CleanAnalog.Core.DiskMap;
using CleanAnalog.Core.FileSystem;
using CleanAnalog.Core.LargeFiles;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Safety;

namespace CleanAnalog.Core.Tests;

public class LargeFilesTests
{
    static LargeFileScanner Scanner(TempMachine m, params string[] exclusions) =>
        new(m.Env, new SafetyPolicy(m.Env, exclusions), new AllocationEstimator(new RoundedAllocatedSize()));

    [Fact]
    public void FindsBigFilesAndSkipsAppDataDotAndHiddenFolders()
    {
        using var m = new TempMachine();
        m.File(Path.Combine(m.Env.Documents, "movie.mkv"), 300_000);
        m.File(Path.Combine(m.Env.Documents, "small.txt"), 1_000);
        m.File(Path.Combine(m.Env.LocalAppData, "Cache", "blob.bin"), 300_000);
        m.File(Path.Combine(m.Env.UserProfile, ".venv", "lib.bin"), 300_000);
        var hidden = Path.Combine(m.Env.UserProfile, "Secret");
        m.File(Path.Combine(hidden, "x.iso"), 300_000);
        File.SetAttributes(hidden, FileAttributes.Directory | FileAttributes.Hidden);
        m.File(Path.Combine(m.Env.UserProfile, "Excluded", "y.zip"), 300_000);

        var r = Scanner(m, Path.Combine(m.Env.UserProfile, "Excluded")).Scan(new LargeFileOptions { MinBytes = 100_000 });
        var item = Assert.Single(r.Items);
        Assert.EndsWith("movie.mkv", item.Path);
        Assert.Equal(nameof(FileKind.Video), item.CategoryId);
        Assert.Equal(Risk.Review, item.Risk);
        Assert.False(item.SelectedByDefault);
        Assert.Equal(RemovalMode.Trash, item.Mode);
    }

    [Fact]
    public void LastUsedPrefersANewerAccessTimeOnlyWhenTrusted()
    {
        var mod = new DateTime(2024, 1, 1, 0, 0, 0, DateTimeKind.Utc);
        var acc = new DateTime(2025, 6, 1, 0, 0, 0, DateTimeKind.Utc);
        Assert.Equal((acc, true), LargeFileScanner.LastUsed(mod, acc, trustAccess: true));
        Assert.Equal((mod, false), LargeFileScanner.LastUsed(mod, acc, trustAccess: false));
        // Access within a day of the write says nothing about opening.
        Assert.Equal((mod, false), LargeFileScanner.LastUsed(mod, mod.AddHours(3), trustAccess: true));
    }

    [Fact]
    public void ReasonsSayHowLongAndWhetherItWasOpened()
    {
        var now = new DateTime(2026, 12, 1, 0, 0, 0, DateTimeKind.Utc);
        Assert.Equal("Opened recently", LargeFileScanner.Reason(now.AddDays(-3), true, now));
        Assert.Equal("Not opened for 1 year", LargeFileScanner.Reason(now.AddDays(-400), true, now));
        Assert.Equal("Not modified for 2 years (no open date)", LargeFileScanner.Reason(now.AddDays(-800), false, now));
        Assert.Equal("Not opened for 3 months", LargeFileScanner.Reason(now.AddDays(-95), true, now));
    }

    [Fact]
    public void KindsByExtension()
    {
        Assert.Equal(FileKind.DiskImage, FileKinds.Of(@"C:\x\disk.VHDX"));
        Assert.Equal(FileKind.DiskImage, FileKinds.Of(@"C:\x\install.wim"));
        Assert.Equal(FileKind.Archive, FileKinds.Of(@"C:\x\a.7z"));
        Assert.Equal(FileKind.Document, FileKinds.Of(@"C:\x\a.pdf"));
        Assert.Equal(FileKind.Image, FileKinds.Of(@"C:\x\a.heic"));
        Assert.Equal(FileKind.Other, FileKinds.Of(@"C:\x\a.dat"));
    }

    [Fact]
    public void FilesLooseInTheHomeFolderAreProtected()
    {
        using var m = new TempMachine();
        var loose = m.File(Path.Combine(m.Env.UserProfile, "loose.iso"), 300_000);
        var policy = new SafetyPolicy(m.Env);
        Assert.False(policy.Check(loose, new RemovalScope { AllowsUserData = true }).Allowed);
        var r = Scanner(m).Scan(new LargeFileOptions { MinBytes = 100_000 });
        Assert.Single(r.Items); // still listed, the screen marks it Protected
    }
}
