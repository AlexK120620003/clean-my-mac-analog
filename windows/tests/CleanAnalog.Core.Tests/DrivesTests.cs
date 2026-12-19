using CleanAnalog.Core.DiskHistory;
using CleanAnalog.Core.DiskMap;
using CleanAnalog.Core.Drives;
using CleanAnalog.Core.FileSystem;
using CleanAnalog.Core.Health;
using CleanAnalog.Core.Journal;
using CleanAnalog.Core.LargeFiles;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Removal;
using CleanAnalog.Core.Safety;

namespace CleanAnalog.Core.Tests;

public class DrivesTests
{
    const long GB = 1_000_000_000;

    static DriveEntry Drive(string name, long total, long free, DriveKind kind = DriveKind.Fixed, bool system = false, string? root = null) =>
        new() { Name = name, Root = root ?? name + "\\", Total = total, Free = free, Kind = kind, IsSystem = system };

    // ---------- enumeration filtering ----------

    [Fact]
    public void LocalKeepsReadyFixedDrivesSystemFirst()
    {
        var all = new[]
        {
            Drive("E:", 64 * GB, 10 * GB, DriveKind.Removable),
            Drive("D:", 2000 * GB, 900 * GB),
            Drive("Z:", 0, 0),                          // no size: not ready
            Drive("C:", 500 * GB, 100 * GB, system: true),
            Drive("D:", 2000 * GB, 900 * GB),           // listed twice
            Drive("N:", 1000 * GB, 1 * GB, DriveKind.Network),
        };
        Assert.Equal(["C:", "D:"], DriveFilter.Local(all).Select(d => d.Name));
        Assert.Equal(["C:", "D:", "E:"], DriveFilter.Local(all, includeRemovable: true).Select(d => d.Name));
    }

    [Fact]
    public void FullestPrefersTheWorstLevelThenTheSystemDrive()
    {
        var c = Drive("C:", 500 * GB, 200 * GB, system: true);
        var d = Drive("D:", 1000 * GB, 20 * GB);   // 2 %: critical
        var e = Drive("E:", 1000 * GB, 300 * GB);
        Assert.Equal("D:", DriveFilter.Fullest([c, d, e])!.Name);
        // All fine: the system drive, even though E: has a smaller share free.
        Assert.Equal("C:", DriveFilter.Fullest([c with { Free = 400 * GB }, e])!.Name);
        Assert.Null(DriveFilter.Fullest([]));
    }

    [Fact]
    public void DisplayShowsTheDriveNameAlsoForADemoStandIn()
    {
        var demo = Drive("D:", 1, 1, root: @"C:\Data\Demo\drive-D");
        Assert.Equal(@"D:\Movies\Trips", demo.Display(@"C:\Data\Demo\drive-D\Movies\Trips"));
        Assert.Equal(@"D:\", demo.Display(@"C:\Data\Demo\drive-D"));
        Assert.Equal(@"D:\Movies", Drive("D:", 1, 1).Display(@"D:\Movies"));
        Assert.Equal("D:", DriveFilter.Of([Drive("C:", 1, 1, system: true, root: @"C:\"), demo], @"C:\Data\Demo\drive-D\x.mkv")!.Name);
    }

    [Fact]
    public void DemoDriveListHasASecondDriveInsideTheDemoFolder()
    {
        var env = PathEnvironment.Demo(@"C:\x\Demo\machine");
        var drives = new DemoDriveList(env).List();
        Assert.Equal(["C:", "D:"], drives.Select(d => d.Name));
        Assert.Equal(@"C:\x\Demo\drive-D", drives[1].Root);
        Assert.True(drives[0].IsSystem);
        Assert.False(PathUtil.IsDriveRoot(drives[1].Root));
    }

    [Fact]
    public void ScanRootsSkipSystemAppAndHiddenFolders()
    {
        using var m = new TempMachine();
        var root = Path.Combine(m.Root, "drive-D");
        foreach (var n in new[] { "$Recycle.Bin", "System Volume Information", "Windows", "Program Files", "Program Files (Arm)", "ProgramData",
                     "WindowsApps", "Recovery", "Users", "SteamLibrary", ".git", "Movies", "Backups", "Excluded" })
            Directory.CreateDirectory(Path.Combine(root, n));
        var hidden = Directory.CreateDirectory(Path.Combine(root, "Hidden stuff"));
        hidden.Attributes |= FileAttributes.Hidden;
        var policy = new SafetyPolicy(m.Env, [Path.Combine(root, "Excluded")]);
        var roots = DriveFolders.ScanRoots(Drive("D:", 1, 1, root: root), m.Env, policy);
        Assert.Equal([Path.Combine(root, "Backups"), Path.Combine(root, "Movies")], roots);
    }

    [Fact]
    public void ScanRootsLeaveOutAFolderThatHoldsTheUserFolder()
    {
        var env = PathEnvironment.Demo(@"D:\Home");   // profile at D:\Home\Users\demo
        var policy = new SafetyPolicy(env);
        var roots = DriveFolders.ScanRoots(Drive("D:", 1, 1), env, policy, _ => [("Home", FileAttributes.Directory), ("Media", FileAttributes.Directory)]);
        Assert.Equal([@"D:\Media"], roots);
    }

    // ---------- policy: user folders on other drives ----------

    static RemovalScope Scope(params string[] roots) => new() { AllowsUserData = true, UserFileRoots = roots };

    [Fact]
    public void UserFileRootsAllowTheRecycleBinOnlyAndNeverTheRoot()
    {
        using var m = new TempMachine();
        var p = new SafetyPolicy(m.Env);
        var scope = Scope(@"D:\Movies", @"D:\Backups");
        Assert.True(p.Check(@"D:\Movies\film.mkv", scope).Allowed);
        Assert.True(p.Check(@"D:\Backups\2020\old.zip", scope).Allowed);
        Assert.False(p.Check(@"D:\Movies\film.mkv", scope, permanent: true).Allowed);   // personal files: bin only
        Assert.False(p.Check(@"D:\Movies", scope).Allowed);                             // the top folder itself
        Assert.False(p.Check(@"D:\loose.mkv", scope).Allowed);                          // straight in the drive root
        Assert.False(p.Check(@"D:\", scope).Allowed);
        Assert.False(p.Check(@"D:\Games\x.pak", scope).Allowed);                        // not a searched folder
        Assert.False(p.Check(@"D:\Movies\$Recycle.Bin\x.mkv", scope).Allowed);          // never past a system folder
        Assert.False(p.Check(@"D:\Movies\mail.pst", scope).Allowed);                    // protected file types still win
    }

    [Fact]
    public void UnusableUserFileRootsAreIgnored()
    {
        using var m = new TempMachine();
        var p = new SafetyPolicy(m.Env);
        foreach (var bad in new[] { @"D:\", @"D:\$Recycle.Bin", @"D:\System Volume Information", @"D:\Program Files", @"D:\WindowsApps",
                     m.Env.Windows, m.Env.ProgramFiles, m.Env.UserProfile, m.Env.LocalAppData, Path.GetDirectoryName(m.Env.UserProfile)!,
                     Path.Combine(Path.GetDirectoryName(m.Env.UserProfile)!, "someone"), m.Root, "relative" })
            Assert.False(p.IsUsableUserFileRoot(bad), bad);
        Assert.True(p.IsUsableUserFileRoot(@"D:\Movies"));
        Assert.False(p.Check(@"D:\$Recycle.Bin\S-1\x", Scope(@"D:\$Recycle.Bin")).Allowed);
        Assert.False(p.Check(@"D:\x\y", Scope(@"D:\")).Allowed);
        Assert.False(p.Check(Path.Combine(m.Env.Windows, "Temp", "x"), Scope(m.Env.Windows)).Allowed);
        Assert.False(p.Check(Path.Combine(m.Env.LocalAppData, "x", "y"), Scope(m.Env.LocalAppData)).Allowed);
    }

    [Fact]
    public void ScopesWithoutUserFileRootsStillRefuseOtherDrives()
    {
        using var m = new TempMachine();
        var p = new SafetyPolicy(m.Env);
        Assert.False(p.Check(@"D:\Movies\film.mkv", new RemovalScope { AllowsUserData = true }).Allowed);
        Assert.False(p.Check(@"D:\Movies\film.mkv", RemovalScope.Roots(m.Env.Temp)).Allowed);
        // Exclusions beat user-file roots.
        var ex = new SafetyPolicy(m.Env, [@"D:\Movies\Keep"]);
        Assert.False(ex.Check(@"D:\Movies\Keep\a.mkv", Scope(@"D:\Movies")).Allowed);
    }

    // ---------- Large Files on another drive ----------

    [Fact]
    public void LargeFilesOnAnotherDriveCarryTheirRootAndGoToTheBin()
    {
        using var m = new TempMachine();
        var root = Path.Combine(m.Root, "drive-D");
        var drive = Drive("D:", 1000 * GB, 400 * GB, root: root);
        var film = m.File(Path.Combine(root, "Movies", "film.mkv"), 300_000);
        m.File(Path.Combine(root, "Movies", "small.txt"), 100);
        m.File(Path.Combine(root, "$Recycle.Bin", "S-1", "$R1.mkv"), 300_000);
        m.File(Path.Combine(root, "pagefile.sys"), 300_000);
        var loose = m.File(Path.Combine(root, "loose.iso"), 300_000);
        var policy = new SafetyPolicy(m.Env);
        var roots = DriveFolders.ScanRoots(drive, m.Env, policy);
        var scanner = new LargeFileScanner(m.Env, policy, new AllocationEstimator(new RoundedAllocatedSize()));
        var r = scanner.ScanDrive(drive, roots, new LargeFileOptions { MinBytes = 100_000 });

        Assert.Equal(new[] { film, loose }.OrderBy(x => x, StringComparer.Ordinal), r.Items.Select(i => i.Path).OrderBy(x => x, StringComparer.Ordinal));
        var f = r.Items.Single(i => i.Path == film);
        Assert.Equal(Path.Combine(root, "Movies"), f.Root);
        Assert.Equal(@"D:\Movies", f.Detail);
        Assert.Null(r.Items.Single(i => i.Path == loose).Root);

        var scope = new RemovalScope { AllowsUserData = true, UserFileRoots = roots };
        Assert.True(policy.Check(film, scope).Allowed);
        Assert.False(policy.Check(loose, scope).Allowed);

        var bin = new FolderRecycleBin(Path.Combine(m.Root, "bin"));
        var remover = new SafeRemover(bin, new FileDeleter(), new DriveVolumeInfo(), new OperationJournal(Path.Combine(m.Root, "ops.jsonl")), () => policy);
        var forGood = remover.Remove(r.Items, new RemoveRequest { ModuleId = "largeFiles", Scope = scope, DryRun = false, ForcePermanent = true });
        Assert.Empty(forGood.Removed);                 // never permanent
        Assert.True(File.Exists(film));
        var report = remover.Remove(r.Items, new RemoveRequest { ModuleId = "largeFiles", Scope = scope, DryRun = false });
        Assert.Equal(film, Assert.Single(report.Removed).Path);
        Assert.False(File.Exists(film));
        Assert.True(File.Exists(loose));
        Assert.Equal(1, remover.Undo(report).Restored);
        Assert.True(File.Exists(film));
    }

    [Fact]
    public void MovedKnownFoldersAreSearchedWithTheUserFolder()
    {
        using var m = new TempMachine();
        var media = Path.Combine(m.Root, "drive-D", "Media", "Videos");
        var env = new PathEnvironment
        {
            UserProfile = m.Env.UserProfile, LocalAppData = m.Env.LocalAppData, RoamingAppData = m.Env.RoamingAppData, Temp = m.Env.Temp,
            ProgramData = m.Env.ProgramData, Windows = m.Env.Windows, ProgramFiles = m.Env.ProgramFiles, ProgramFilesX86 = m.Env.ProgramFilesX86,
            SystemDrive = m.Env.SystemDrive, Documents = m.Env.Documents, Desktop = m.Env.Desktop, Downloads = m.Env.Downloads,
            Pictures = m.Env.Pictures, Videos = media, Music = m.Env.Music, IsDemo = true,
        };
        var clip = m.File(Path.Combine(media, "clip.mp4"), 300_000);
        Assert.Equal([media], DriveFolders.MovedKnownFolders(env));
        var policy = new SafetyPolicy(env);
        var r = new LargeFileScanner(env, policy, new AllocationEstimator(new RoundedAllocatedSize())).Scan(new LargeFileOptions { MinBytes = 100_000 });
        Assert.Contains(r.Items, i => i.Path == clip);
        Assert.True(policy.Check(clip, new RemovalScope { AllowsUserData = true }).Allowed);
    }

    // ---------- health ----------

    [Fact]
    public void LowSpaceAlertNamesTheOtherDrive()
    {
        var alerts = HealthAlertRules.Active(new HealthInputs { DiskFreeBytes = 5 * GB, DiskTotalBytes = 1000 * GB, DiskName = "D:" });
        Assert.Contains(alerts, a => a.Kind == HealthAlertKind.LowDisk && a.Title.Contains("D:"));
        var sys = HealthAlertRules.Active(new HealthInputs { DiskFreeBytes = 5 * GB, DiskTotalBytes = 1000 * GB });
        Assert.Contains(sys, a => a.Title == "System disk almost full");
    }
}

public class MultiDriveHistoryTests
{
    const long GB = 1_000_000_000;
    static readonly DateTimeOffset Now = new(2026, 12, 10, 12, 0, 0, TimeSpan.Zero);

    [Fact]
    public void OldSampleLinesStillParseAndNewOnesKeepOtherDrives()
    {
        var dir = Path.Combine(Path.GetTempPath(), "ca-dh-" + Guid.NewGuid().ToString("N")[..8]);
        try
        {
            var file = Path.Combine(dir, "samples.jsonl");
            Directory.CreateDirectory(dir);
            // A line written by an older build (no "drives").
            File.WriteAllText(file, """{"date":"2026-12-09T10:00:00+00:00","free":100000000000,"total":500000000000}""" + "\n");
            var store = new JsonlDiskHistoryStore(file);
            store.Append(new DiskSample
            {
                Date = Now, Free = 90 * GB, Total = 500 * GB,
                Drives = new() { ["D:"] = new DriveReading(400 * GB, 1000 * GB) },
            });
            var all = store.Load();
            Assert.Equal(2, all.Count);
            Assert.Null(all[0].Drives);
            Assert.Equal(100 * GB, all[0].Free);
            Assert.Equal(400 * GB, all[1].Drives!["D:"].Free);
            Assert.Contains("\"drives\":{\"D:\":{\"free\":400000000000,\"total\":1000000000000}}", File.ReadAllLines(file)[1]);
        }
        finally { try { Directory.Delete(dir, true); } catch { } }
    }

    [Fact]
    public void DriveHistoryProjectsOneDrive()
    {
        var samples = new List<DiskSample>
        {
            new() { Date = Now.AddDays(-2), Free = 100 * GB, Total = 500 * GB },
            new() { Date = Now.AddDays(-1), Free = 95 * GB, Total = 500 * GB, Drives = new() { ["D:"] = new(410 * GB, 1000 * GB) } },
            new() { Date = Now, Free = 90 * GB, Total = 500 * GB, Drives = new() { ["D:"] = new(380 * GB, 1000 * GB), ["E:"] = new(5 * GB, 64 * GB) },
                    Folders = new() { [@"C:\Users\a"] = 1 }, Roots = [@"C:\Users\a"] },
        };
        Assert.Equal(["D:", "E:"], DriveHistory.Names(samples));
        var d = DriveHistory.For(samples, "d:");
        Assert.Equal([410 * GB, 380 * GB], d.Select(s => s.Free));
        Assert.All(d, s => { Assert.Equal(1000 * GB, s.Total); Assert.False(s.HasFolders); });
        Assert.Equal(3, DriveHistory.For(samples, null).Count);
        Assert.Equal(3, DriveHistory.For(samples, "C:", "C:").Count);
        // The timeline works on the projection (free space only, no folder breakdown).
        var t = DiskHistoryAnalysis.Timeline(d, DiskHistoryPeriod.Week, null, [], PathEnvironment.Demo(@"C:\demo"), Now);
        Assert.NotNull(t);
        Assert.Equal(-30 * GB, t!.FreeChange);
        Assert.Null(t.Comparison);
    }

    [Fact]
    public async Task RecorderStoresOtherDrivesWithEverySample()
    {
        var store = new InMemoryDiskHistoryStore();
        var env = PathEnvironment.Demo(@"C:\demo-nonexistent");
        var r = new DiskHistoryRecorder(store, new FixedSpace(), new BatteryPower(), new DiskWalker(new AllocationEstimator(new RoundedAllocatedSize())), env,
            () => [], () => [], () => Now)
        {
            OtherDrives = () => new Dictionary<string, DriveReading> { ["D:"] = new(123 * GB, 1000 * GB) },
        };
        Assert.True(await r.TickAsync());
        var s = Assert.Single(store.Load());
        Assert.Equal(50 * GB, s.Free);
        Assert.Equal(123 * GB, s.Drives!["D:"].Free);
        // A failing drive query never breaks the system-drive sample.
        r.OtherDrives = () => throw new IOException("gone");
        Assert.Null(r.Live()!.Drives);
    }

    [Fact]
    public void DemoHistoryHasTheSecondDrive()
    {
        var env = PathEnvironment.Demo(@"C:\demo");
        var samples = DiskHistoryDemo.Generate(env, Now);
        Assert.All(samples, s => Assert.True(s.Drives?.ContainsKey("D:")));
        var d = DriveHistory.For(samples, "D:");
        Assert.InRange(d[^1].Free, DemoDriveList.DataFree - GB, DemoDriveList.DataFree);
        Assert.True(d[0].Free > d[^1].Free);
    }

    [Fact]
    public void PruneKeepsDriveReadings()
    {
        var samples = Enumerable.Range(0, 48).Select(h => new DiskSample
        {
            Date = Now.AddDays(-30).AddHours(h), Free = 10 * GB, Total = 100 * GB,
            Drives = new() { ["D:"] = new(h * GB, 1000 * GB) },
        }).ToList();
        var kept = DiskHistoryPolicy.Prune(samples, Now);
        Assert.InRange(kept.Count, 2, 3);
        Assert.All(kept, s => Assert.NotNull(s.Drives));
    }

    sealed class FixedSpace : IDiskSpace
    {
        public (long Free, long Total)? Query(string path) => (50 * GB, 500 * GB);
    }

    sealed class BatteryPower : IPowerSource
    {
        public bool OnBattery() => true; // no folder check on the first tick
    }
}
