using CleanAnalog.Core.DiskMap;
using CleanAnalog.Core.Drives;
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
    public void GameLibraryNames()
    {
        // Launcher folders count anywhere.
        Assert.True(GameLibraries.IsGameFolder(@"D:\SteamLibrary"));
        Assert.True(GameLibraries.IsGameFolder(@"E:\Stuff\Epic Games"));
        Assert.True(GameLibraries.IsGameFolder(@"D:\Launchers\GOG Galaxy"));
        Assert.True(GameLibraries.IsGameFolder(@"F:\XboxGames"));
        Assert.True(GameLibraries.IsGameFolder(@"D:\Riot Games"));
        Assert.True(GameLibraries.IsGameFolder(@"D:\Battle.net"));
        Assert.True(GameLibraries.IsGameFolder(@"D:\Steam\steamapps"));
        // Plain names only at the top of a drive or of a given folder.
        Assert.True(GameLibraries.IsGameFolder(@"D:\Games"));
        Assert.True(GameLibraries.IsGameFolder(@"D:\games\"));
        Assert.True(GameLibraries.IsGameFolder(@"C:\Users\u\Games", @"C:\Users\u"));
        Assert.False(GameLibraries.IsGameFolder(@"D:\Downloads\Games"));
        Assert.False(GameLibraries.IsGameFolder(@"D:\Movies"));
        Assert.False(GameLibraries.IsGameFolder(@"D:\"));
    }

    [Fact]
    public void GameLibrariesOnAnotherDriveAndInTheUserFolderAreNotOffered()
    {
        using var m = new TempMachine();
        var root = Path.Combine(m.Root, "drive-D");
        var drive = new DriveEntry { Name = "D:", Root = root, Total = 1_000_000_000_000, Free = 400_000_000_000, Kind = DriveKind.Fixed };
        var film = m.File(Path.Combine(root, "Movies", "film.mkv"), 300_000);
        m.File(Path.Combine(root, "Games", "Witcher 3", "content", "bundle.dat"), 300_000);
        m.File(Path.Combine(root, "SteamLibrary", "steamapps", "common", "X", "data.pak"), 300_000);
        m.File(Path.Combine(root, "Stuff", "Epic Games", "Fortnite", "pak.ucas"), 300_000);
        var stuff = m.File(Path.Combine(root, "Stuff", "Games", "setup.iso"), 300_000);   // "Games" deeper down is an ordinary folder
        var policy = new SafetyPolicy(m.Env);
        var roots = DriveFolders.ScanRoots(drive, m.Env, policy);
        var scanner = new LargeFileScanner(m.Env, policy, new AllocationEstimator(new RoundedAllocatedSize()));
        var r = scanner.ScanDrive(drive, roots, new LargeFileOptions { MinBytes = 100_000 });
        Assert.Equal(new[] { film, stuff }.OrderBy(x => x, StringComparer.Ordinal), r.Items.Select(i => i.Path).OrderBy(x => x, StringComparer.Ordinal));

        m.File(Path.Combine(m.Env.UserProfile, "Games", "Old Game", "data.bin"), 300_000);
        var doc = m.File(Path.Combine(m.Env.Documents, "talk.mp4"), 300_000);
        var home = scanner.Scan(new LargeFileOptions { MinBytes = 100_000 });
        Assert.Equal(doc, Assert.Single(home.Items).Path);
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
