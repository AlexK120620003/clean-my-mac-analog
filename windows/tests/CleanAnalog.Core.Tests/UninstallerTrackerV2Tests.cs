using CleanAnalog.Core.Apps;
using CleanAnalog.Core.FileSystem;
using CleanAnalog.Core.Journal;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Removal;
using CleanAnalog.Core.Safety;
using CleanAnalog.Core.Services;
using CleanAnalog.Core.Startup;

namespace CleanAnalog.Core.Tests;

/// <summary>Install Tracker v2: synthetic tracer events reduced to an install record. Nothing is traced for real.</summary>
public class InstallTraceReducerTests
{
    static readonly PathEnvironment Env = PathEnvironment.Demo(@"C:\demo");
    const int Explorer = 1200, Setup = 100, Child = 101, Msi = 880, Other = 300;

    static TraceEvent Start(int pid, int ppid, string image, long t = 0) => new() { Op = TraceOps.Start, Pid = pid, ParentPid = ppid, Image = image, Time = t };
    static TraceEvent Stop(int pid, long t) => new() { Op = TraceOps.Stop, Pid = pid, Time = t };
    static TraceEvent Running(int pid, string image) => new() { Op = TraceOps.Running, Pid = pid, Image = image };
    static TraceEvent Create(int pid, string path, bool dir = false, long t = 10) => new() { Op = TraceOps.FileCreate, Pid = pid, Path = path, IsDirectory = dir ? true : null, Time = t };
    static TraceEvent Delete(int pid, string path, long t = 20) => new() { Op = TraceOps.FileDelete, Pid = pid, Path = path, Time = t };
    static TraceEvent Key(int pid, string key, long t = 10) => new() { Op = TraceOps.KeyCreate, Pid = pid, Key = key, Time = t };
    static TraceEvent Value(int pid, string key, string name, bool? existed, long t = 10) => new() { Op = TraceOps.ValueSet, Pid = pid, Key = key, Value = name, Existed = existed, Time = t };

    static string Pf(params string[] parts) => Path.Combine([Env.ProgramFiles, .. parts]);

    static InstallRecord Reduce(IEnumerable<TraceEvent> events, int? root = Setup) =>
        InstallTraceReducer.Reduce(events, new ReduceOptions { Env = Env, RootPid = root, OwnDataDir = Path.Combine(Env.LocalAppData, "CleanAnalog") });

    static List<TraceEvent> Base() =>
    [
        Running(Explorer, "explorer.exe"),
        Running(Msi, "msiexec.exe"),
        new() { Op = TraceOps.Ready },
        Start(Setup, Explorer, @"C:\demo\Downloads\setup.exe", 1),
        Start(Child, Setup, @"C:\demo\Downloads\setup-child.exe", 2),
        Start(Other, Explorer, @"C:\demo\AppData\Local\OneDrive\OneDrive.exe", 3),
    ];

    [Fact]
    public void FollowsTheSetupsProcessTreeOnly()
    {
        var log = Base();
        log.Add(Create(Setup, Pf("Vendor"), dir: true));
        log.Add(Create(Child, Path.Combine(Env.RoamingAppData, "Vendor", "settings.json")));
        log.Add(Create(Other, Path.Combine(Env.Documents, "OneDrive notes.txt")));
        log.Add(Stop(Child, 50));
        log.Add(Stop(Setup, 60));
        var r = Reduce(log);
        Assert.Equal([Pf("Vendor")], r.CreatedFolders);
        Assert.Equal([Path.Combine(Env.RoamingAppData, "Vendor", "settings.json")], r.CreatedFiles);
        Assert.Equal(1, r.OtherPrograms);
        Assert.Contains("setup.exe", r.Processes);
        Assert.Contains("setup-child.exe", r.Processes);
        Assert.DoesNotContain("OneDrive.exe", r.Processes);
    }

    [Fact]
    public void RootNamedLateStillAttributesItsEarlierChildren()
    {
        // The app writes the root line only after the setup started, and may never pass RootPid.
        var log = Base();
        log.Add(Create(Child, Pf("Late", "a.dll")));
        log.Add(Stop(Child, 30));
        log.Add(new TraceEvent { Op = TraceOps.Root, Pid = Setup, Time = 40 });
        var r = Reduce(log, root: null);
        Assert.Equal([Pf("Late", "a.dll")], r.CreatedFiles);
    }

    [Fact]
    public void WindowsInstallerCountsWhileTheSetupRunsAndForAGracePeriod()
    {
        var log = Base();
        log.Add(Create(Msi, Pf("MsiApp"), dir: true, t: 10));          // while the setup runs
        log.Add(Stop(Child, 15));
        log.Add(Stop(Setup, 20));
        log.Add(Create(Msi, Pf("MsiLate.txt"), t: 20 + 5_000));        // inside the 15 s grace
        log.Add(Create(Msi, Pf("SomeoneElse.txt"), t: 20 + 60_000));   // later: another install
        var r = Reduce(log);
        Assert.Contains(Pf("MsiApp"), r.CreatedFolders);
        Assert.Contains(Pf("MsiLate.txt"), r.CreatedFiles);
        Assert.DoesNotContain(Pf("SomeoneElse.txt"), r.CreatedFiles);
    }

    [Fact]
    public void NoProcessTreeMeansNothingIsAttributed()
    {
        var log = Base();
        log.Add(Create(Setup, Pf("X"), dir: true));
        var r = Reduce(log, root: null);
        Assert.Equal(0, r.Count);
    }

    [Fact]
    public void FiltersNoiseAndTemporaryFiles()
    {
        var temp = Path.Combine(Env.Temp, "nsq1.tmp");
        var log = Base();
        log.Add(Create(Setup, temp, dir: true));
        log.Add(Create(Setup, Path.Combine(temp, "System.dll")));
        log.Add(Create(Setup, Path.Combine(Env.Windows, "Prefetch", "SETUP.EXE-1234.pf")));
        log.Add(Create(Setup, Path.Combine(Env.LocalAppData, "CleanAnalog", "x.json")));
        log.Add(Create(Setup, Path.Combine(Env.Windows, "System32", "vendor.dll")));
        // Created and deleted again outside Temp: temporary, not recorded.
        log.Add(Create(Setup, Pf("Vendor", "unpack.bin")));
        log.Add(Delete(Setup, Pf("Vendor", "unpack.bin")));
        log.Add(Key(Setup, @"HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\RecentDocs\x"));
        log.Add(Key(Setup, @"HKLM\SYSTEM\CurrentControlSet\Control\Something"));
        var r = Reduce(log);
        Assert.Empty(r.CreatedFolders);
        Assert.Empty(r.CreatedFiles);
        Assert.Empty(r.CreatedKeys);
        Assert.True(r.Noise >= 4, $"noise {r.Noise}");
        Assert.True(r.Temporary >= 1);
        // A DLL put in System32 is reported, never removed.
        Assert.Contains(r.Kept, k => k.Target == Path.Combine(Env.Windows, "System32", "vendor.dll"));
    }

    [Fact]
    public void KeepsTopmostItemsShortcutsAndRenames()
    {
        var lnk = Path.Combine(FolderIndex.StartMenu(Env), "Vendor App.lnk");
        var log = Base();
        log.Add(Create(Setup, Pf("Vendor"), dir: true));
        log.Add(Create(Setup, Pf("Vendor", "app.exe")));
        log.Add(Create(Setup, Pf("Vendor", "bin"), dir: true));
        log.Add(Create(Setup, Pf("Vendor", "bin", "core.dll")));
        log.Add(Create(Setup, lnk));
        log.Add(Create(Setup, Path.Combine(Env.LocalAppData, "Vendor.partial")));
        log.Add(new TraceEvent { Op = TraceOps.FileRename, Pid = Setup, Path = Path.Combine(Env.LocalAppData, "Vendor.partial"), NewPath = Path.Combine(Env.LocalAppData, "Vendor.cfg"), Time = 30 });
        var r = Reduce(log);
        Assert.Equal([Pf("Vendor")], r.CreatedFolders);
        Assert.Contains(lnk, r.CreatedFiles);
        Assert.Contains(lnk, r.Shortcuts);
        Assert.Contains(Path.Combine(Env.LocalAppData, "Vendor.cfg"), r.CreatedFiles);
        Assert.DoesNotContain(Path.Combine(Env.LocalAppData, "Vendor.partial"), r.CreatedFiles);
        Assert.DoesNotContain(Pf("Vendor", "app.exe"), r.CreatedFiles);
    }

    [Fact]
    public void DropsWhatIsGoneByTheEnd()
    {
        var log = Base();
        log.Add(Create(Setup, Pf("Gone"), dir: true));
        log.Add(Create(Setup, Pf("Stays"), dir: true));
        var r = InstallTraceReducer.Reduce(log, new ReduceOptions { Env = Env, RootPid = Setup, PathExists = p => !p.EndsWith("Gone") });
        Assert.Equal([Pf("Stays")], r.CreatedFolders);
    }

    [Fact]
    public void RecordsValuesAddedToExistingKeysOneByOne()
    {
        const string run = @"HKCU\Software\Microsoft\Windows\CurrentVersion\Run";
        var log = Base();
        log.Add(Key(Setup, @"HKCU\Software\Vendor"));
        log.Add(Key(Setup, @"HKCU\Software\Vendor\App"));
        log.Add(Value(Setup, @"HKCU\Software\Vendor\App", "Theme", false));                    // inside a new key: goes with it
        log.Add(Value(Setup, run, "VendorTray", false));                                       // new value in an existing key
        log.Add(Value(Setup, @"HKCU\Software\Classes\.txt\OpenWithProgids", "Vendor.txt", null)); // Windows did not say
        log.Add(Value(Setup, @"HKCU\Software\Classes\.txt", "", true));                          // changed, not added
        log.Add(Value(Setup, @"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon", "Shell", false)); // never removed
        log.Add(Value(Setup, run, "Updater", false));
        log.Add(new TraceEvent { Op = TraceOps.ValueDelete, Pid = Setup, Key = run, Value = "Updater", Time = 30 }); // removed again
        var r = Reduce(log);
        Assert.Equal([@"HKCU\Software\Vendor"], r.CreatedKeys);
        Assert.Contains(r.AddedValues, v => v.Key == run && v.Name == "VendorTray" && v.Certain);
        Assert.Contains(r.AddedValues, v => v.Name == "Vendor.txt" && !v.Certain);
        Assert.DoesNotContain(r.AddedValues, v => v.Name is "Theme" or "Updater" or "Shell" or "");
        Assert.Contains(r.Kept, k => k.Kind == "Registry value" && k.Target.Contains(@"Classes\.txt") && k.Reason.Contains("existed before"));
        Assert.Contains(r.Kept, k => k.Target.Contains("Winlogon") && k.Reason.StartsWith("Protected"));
    }

    [Fact]
    public void ServicesAndTasksAreRecognised()
    {
        var log = Base();
        log.Add(Key(Setup, @"HKLM\SYSTEM\CurrentControlSet\Services\VendorSvc"));
        log.Add(Create(Setup, Path.Combine(Env.Windows, "System32", "Tasks", "Vendor Updater")));
        log.Add(Create(Setup, Path.Combine(Env.Windows, "System32", "Tasks", "Microsoft", "Windows", "X")));
        var r = Reduce(log).WithLists(new InstallDiff { AddedServices = ["VendorSvc", "OtherSvc"], AddedFirewallRules = ["{RULE}"] });
        Assert.Equal(["VendorSvc", "OtherSvc"], r.Services);
        Assert.Equal([@"\Vendor Updater"], r.Tasks);
        Assert.Equal(["{RULE}"], r.FirewallRules);
        var diff = r.ToDiff(["HKLM\\Vendor"]);
        Assert.Equal(["HKLM\\Vendor"], diff.NewPrograms);
        Assert.Equal(r.Count, diff.Count);
    }

    [Fact]
    public void TraceLogRoundTripsAndSkipsACutOffLine()
    {
        var dir = Path.Combine(Path.GetTempPath(), "ca-trace-" + Guid.NewGuid().ToString("N")[..8]);
        Directory.CreateDirectory(dir);
        try
        {
            var file = Path.Combine(dir, "t.jsonl");
            var e = Value(Setup, @"HKCU\Software\X", "v", null);
            File.WriteAllText(file, TraceLog.Line(new TraceEvent { Op = TraceOps.Ready }) + "\n" + TraceLog.Line(e) + "\n" + "{\"op\":\"fcre");
            Assert.True(TraceLog.IsReady(file));
            var read = TraceLog.Read(file);
            Assert.Equal(2, read.Count);
            Assert.Equal(e, read[1]);
            Assert.Null(read[1].Existed);
            Assert.DoesNotContain("prev", TraceLog.Line(e)); // nulls are not written
        }
        finally { Directory.Delete(dir, true); }
    }

    [Theory]
    [InlineData(@"\Device\HarddiskVolume3\Program Files\X\a.exe", @"C:\Program Files\X\a.exe")]
    [InlineData(@"\Device\HarddiskVolume3", @"C:\")]
    [InlineData(@"\Device\HarddiskVolume12\Games\b.dll", @"D:\Games\b.dll")]
    [InlineData(@"\??\c:\Temp\x", @"C:\Temp\x")]
    [InlineData(@"\Device\HarddiskVolume3\Program Files\X\a.exe:Zone.Identifier", null)]
    [InlineData(@"\Device\Mup\server\share\x", null)]
    [InlineData(@"\Device\HarddiskVolume9\x", null)]
    [InlineData(@"\Device\HarddiskVolume1\x", null)]
    public void DevicePathsBecomeDosPaths(string nt, string? dos)
    {
        var map = new DevicePathMap(new Dictionary<string, string> { ["C:"] = @"\Device\HarddiskVolume3", ["D:"] = @"\Device\HarddiskVolume12" });
        Assert.Equal(dos, map.ToDos(nt));
    }

    [Theory]
    [InlineData(@"\REGISTRY\MACHINE\SOFTWARE\Vendor", @"HKLM\SOFTWARE\Vendor")]
    [InlineData(@"\REGISTRY\USER\S-1-5-21-1-2-3-1001\Software\Vendor", @"HKCU\Software\Vendor")]
    [InlineData(@"\REGISTRY\USER\S-1-5-21-1-2-3-1001_Classes\.txt", @"HKCU\Software\Classes\.txt")]
    [InlineData(@"\REGISTRY\USER\S-1-5-21-9-9-9-1002\Software\Vendor", null)]
    [InlineData(@"\REGISTRY\A\{guid}\x", null)]
    public void KernelRegistryNamesBecomeHivePaths(string nt, string? display) =>
        Assert.Equal(display, NtRegistryPath.ToDisplay(nt, "S-1-5-21-1-2-3-1001"));

    [Fact]
    public void RegistryNamesCombine()
    {
        Assert.Equal(@"\REGISTRY\MACHINE\SOFTWARE\Vendor\App", NtRegistryPath.Combine(@"\REGISTRY\MACHINE\SOFTWARE\", @"Vendor\App"));
        Assert.Equal(@"\REGISTRY\MACHINE\X", NtRegistryPath.Combine(@"\REGISTRY\USER\S", @"\REGISTRY\MACHINE\X"));
        Assert.Equal("rel", NtRegistryPath.Combine(null, "rel"));
    }
}

/// <summary>Which processes are closed before removal, with pretend processes only.</summary>
public class ProgramProcessTests
{
    static readonly PathEnvironment Env = PathEnvironment.Demo(@"C:\demo");
    static string App(params string[] p) => Path.Combine([Env.ProgramFiles, "Vendor", .. p]);

    static RunningProcess P(int pid, string? image, int session = 1, bool window = true, bool critical = false) => new()
    {
        Pid = pid, Name = Path.GetFileName(image ?? "x.exe"), ImagePath = image, SessionId = session, HasWindow = window, IsCritical = critical,
        WindowTitle = window ? "Vendor" : null, Started = new DateTimeOffset(2026, 1, 1, 0, 0, 0, TimeSpan.Zero).AddSeconds(pid),
    };

    [Fact]
    public void SelectsOnlyProcessesRunningFromItsFolder()
    {
        var all = new[]
        {
            P(500, App("vendor.exe")),
            P(501, App("bin", "helper.exe"), window: false),
            P(502, Path.Combine(Env.ProgramFiles, "Other", "other.exe")),
            P(503, App("critical.exe"), critical: true),
            P(504, App("svc.exe"), session: 0),
            P(505, App("theirs.exe"), session: 2),
            P(506, App("registered-service.exe")),
            P(507, App("..", "Vendor", "sneaky.exe")),
            P(508, null),
            P(999, App("self.exe")),
            P(4, App("system.exe")),
            P(509, App("msiexec.exe")),
        };
        var services = new[] { new ServiceInfo("VendorSvc", "Vendor", "Auto", false, "Running", $"\"{App("registered-service.exe")}\" -run", null) };
        var sel = ProgramProcesses.Select(all, App(), services, Env, currentSession: 1, selfPid: 999);
        Assert.Equal([500, 501], sel.ToClose.Select(p => p.Pid));
        Assert.Equal(["VendorSvc"], sel.Services);
        var why = sel.Skipped.ToDictionary(s => s.Process.Pid, s => s.Reason);
        Assert.StartsWith("A critical", why[503]);
        Assert.StartsWith("A service", why[504]);
        Assert.StartsWith("Runs in another user's session", why[505]);
        Assert.StartsWith("A service", why[506]);
        Assert.Equal("CleanAnalog itself", why[999]);
        Assert.Equal("A Windows process", why[4]);
        Assert.Equal("A Windows process", why[509]);
        Assert.False(why.ContainsKey(502));
        Assert.False(why.ContainsKey(507));
    }

    [Fact]
    public void NeverForSharedOrMissingFolders()
    {
        var all = new[] { P(500, Path.Combine(Env.ProgramFiles, "a.exe")), P(501, Path.Combine(Env.Windows, "explorer.exe")) };
        Assert.True(ProgramProcesses.Select(all, Env.ProgramFiles, null, Env, 1, 999).IsEmpty);
        Assert.True(ProgramProcesses.Select(all, Env.Windows, null, Env, 1, 999).IsEmpty);
        Assert.True(ProgramProcesses.Select(all, null, null, Env, 1, 999).IsEmpty);
    }

    sealed class FakeControl(List<RunningProcess> list) : IProcessControl
    {
        public List<int> Killed { get; } = [];
        public List<int> Asked { get; } = [];
        public IReadOnlyList<RunningProcess> List() => list.ToList();
        public RunningProcess? Find(int pid) => list.FirstOrDefault(p => p.Pid == pid);
        public int CurrentSessionId => 1;
        public int CurrentProcessId => 999;
        public bool RequestClose(int pid)
        {
            Asked.Add(pid);
            if (Find(pid) is not { HasWindow: true } p) return false;
            list.Remove(p);
            return true;
        }
        public string? Kill(int pid)
        {
            Killed.Add(pid);
            if (pid == 777) return "Access is denied";
            list.RemoveAll(p => p.Pid == pid);
            return null;
        }
    }

    [Fact]
    public async Task ClosesPolitelyThenEndsOnlyWhatIsLeft()
    {
        var a = P(500, App("vendor.exe"));
        var b = P(501, App("helper.exe"), window: false);
        var control = new FakeControl([a, b]);
        var closer = new ProgramCloser(control);

        var dry = await closer.CloseAsync([a, b], TimeSpan.FromMilliseconds(10), dryRun: true);
        Assert.True(dry.DryRun);
        Assert.Empty(control.Asked);
        Assert.Empty(closer.ForceEnd([a, b], dryRun: true).Closed);
        Assert.Empty(control.Killed);

        var r = await closer.CloseAsync([a, b], TimeSpan.FromMilliseconds(300), dryRun: false);
        Assert.Equal([500], r.Closed.Select(p => p.Pid));
        Assert.Equal([501], r.StillRunning.Select(p => p.Pid));
        var f = closer.ForceEnd(r.StillRunning, dryRun: false);
        Assert.Equal([501], f.Closed.Select(p => p.Pid));
        Assert.Equal([501], control.Killed);
    }

    [Fact]
    public void NeverEndsAProcessWhoseIdWasReused()
    {
        var old = P(600, App("vendor.exe"));
        var reused = old with { Started = old.Started!.Value.AddMinutes(5), ImagePath = Path.Combine(Env.Windows, "notepad.exe"), Name = "notepad.exe" };
        var control = new FakeControl([reused]);
        var f = new ProgramCloser(control).ForceEnd([old], dryRun: false);
        Assert.Empty(control.Killed);
        Assert.Equal([600], f.Closed.Select(p => p.Pid)); // the original is gone
    }

    [Fact]
    public void ReportsProcessesThatCannotBeEnded()
    {
        var p = P(777, App("guarded.exe"), window: false);
        var f = new ProgramCloser(new FakeControl([p])).ForceEnd([p], dryRun: false);
        Assert.Single(f.Errors);
        Assert.Equal([777], f.StillRunning.Select(x => x.Pid));
    }
}

/// <summary>Deletion at restart: our list, PendingFileRenameOperations edits and the planner. Nothing is scheduled for real.</summary>
public class RebootDeleteTests
{
    [Fact]
    public void RemovesOnlyOurDeleteEntries()
    {
        string[] current =
        [
            @"\??\C:\Other\old.dll", @"\??\C:\Other\new.dll",       // someone else's rename
            @"\??\C:\Demo\Vendor\a.dll", "",                          // ours
            @"\??\C:\Other\gone.tmp", "",                            // someone else's delete
            @"\??\C:\Demo\Vendor", "",                               // ours
            @"\??\C:\Demo\Vendor\b.dll", @"!\??\C:\Demo\Vendor\c.dll", // a rename of a path we also list: not ours
        ];
        var ops = PendingRenameOps.Parse(current);
        Assert.Equal(5, ops.Count);
        Assert.Equal(@"C:\Demo\Vendor\a.dll", ops[1].SourcePath);
        Assert.True(ops[1].IsDelete);
        Assert.Equal(2, PendingRenameOps.CountScheduled(ops, [@"C:\Demo\Vendor\a.dll", @"c:\demo\vendor"]));

        var (result, removed) = PendingRenameOps.RemoveDeletes(current, [@"C:\Demo\Vendor\a.dll", @"C:\Demo\Vendor", @"C:\Demo\Vendor\b.dll"]);
        Assert.Equal(2, removed);
        Assert.Equal([@"\??\C:\Other\old.dll", @"\??\C:\Other\new.dll", @"\??\C:\Other\gone.tmp", "", @"\??\C:\Demo\Vendor\b.dll", @"!\??\C:\Demo\Vendor\c.dll"], result);
        Assert.Equal(current, PendingRenameOps.Format(ops));
        Assert.Empty(PendingRenameOps.RemoveDeletes(null, ["x"]).Result);
    }

    [Fact]
    public void PendingListAddsCancelsAndReconciles()
    {
        using var m = new TempMachine();
        var store = new PendingRebootStore(Path.Combine(m.Root, "data", "pending-restart.json"));
        var a = new PendingRebootItem { Path = Path.Combine(m.Env.RoamingAppData, "Vendor"), IsDirectory = true, AppName = "Vendor", Entries = [Path.Combine(m.Env.RoamingAppData, "Vendor")] };
        var b = new PendingRebootItem { Path = Path.Combine(m.Env.LocalAppData, "Vendor.log"), AppName = "Vendor", Entries = [Path.Combine(m.Env.LocalAppData, "Vendor.log")] };
        store.Add([a, b]);
        store.Add([a with { SizeBytes = 5 }]);
        Assert.Equal(2, store.Load().Count);
        Assert.Equal(5, store.Load().Single(i => i.Path == a.Path).SizeBytes);

        // After a restart: a was deleted, b is no longer scheduled but still there.
        Directory.CreateDirectory(Path.GetDirectoryName(b.Path)!);
        File.WriteAllText(b.Path, "x");
        var r = PendingRebootStore.Reconcile(store.Load(), [], p => File.Exists(p) || Directory.Exists(p));
        Assert.Single(r.Removed, i => i.Path == a.Path);
        Assert.Single(r.NotRemoved, i => i.Path == b.Path);
        Assert.Empty(r.Pending);

        var ops = PendingRenameOps.Parse([PendingRenameOps.ToNt(b.Path), ""]);
        Assert.Single(PendingRebootStore.Reconcile(store.Load(), ops, _ => true).Pending);

        store.Remove([a, b]);
        Assert.Empty(store.Load());
        Assert.False(File.Exists(store.File));
    }

    static AppTrace FileTrace(string path, bool dir, TraceConfidence c = TraceConfidence.High, string? prot = null) => new()
    {
        Kind = dir ? TraceKind.Folder : TraceKind.File, Target = path, Name = Path.GetFileName(path), Reason = "test", Confidence = c, ProtectedReason = prot,
        Item = new ScanItem
        {
            Path = path, IsDirectory = dir, ModuleId = "uninstaller", CategoryId = "tracked", Risk = Risk.Review, Reason = "test", Tag = "high",
        }.Normalized(),
    };

    [Fact]
    public void PlansOnlyHighConfidenceScanItemsThePolicyAllows()
    {
        using var m = new TempMachine();
        var folder = Path.Combine(m.Env.RoamingAppData, "Vendor");
        m.File(Path.Combine(folder, "a.dat"));
        m.File(Path.Combine(folder, "sub", "b.dat"));
        var data = FileTrace(folder, dir: true);
        var low = FileTrace(Path.Combine(m.Env.LocalAppData, "Maybe"), dir: true, TraceConfidence.Low);
        var notScanned = FileTrace(Path.Combine(m.Env.LocalAppData, "Elsewhere.log"), dir: false);
        var windows = FileTrace(Path.Combine(m.Env.Windows, "System32", "vendor.dll"), dir: false);
        var prot = FileTrace(Path.Combine(m.Env.LocalAppData, "Shared"), dir: true, prot: "Shared");
        var scanned = new[] { data, low, windows, prot };
        var plan = RebootDeletePlanner.Plan(
            [new(data, "Vendor", null), new(low, "Vendor", null), new(notScanned, "Vendor", null), new(windows, "Vendor", null), new(prot, "Vendor", null)],
            scanned, new SafetyPolicy(m.Env), m.Env);
        var item = Assert.Single(plan.Items);
        Assert.Equal(folder, item.Path);
        // Files first, then folders deepest first, then the folder itself (each must be empty when Windows gets to it).
        Assert.Equal(Path.Combine(folder, "a.dat"), item.Entries[0]);
        Assert.Equal(folder, item.Entries[^1]);
        Assert.True(item.Entries.ToList().IndexOf(Path.Combine(folder, "sub", "b.dat")) < item.Entries.ToList().IndexOf(Path.Combine(folder, "sub")));
        Assert.Equal(4, plan.Refused.Count);
    }

    [Theory]
    [InlineData(@"relative\path")]
    [InlineData(@"\\server\share\x")]
    [InlineData(@"C:\")]
    [InlineData(@"C:\demo\..\Windows")]
    [InlineData(@"C:\a\b.txt:stream")]
    public void RejectsBadEntries(string path) => Assert.NotNull(RebootList.CheckEntry(path, @"C:\Windows"));

    [Fact]
    public void RejectsWindowsEntries() => Assert.NotNull(RebootList.CheckEntry(@"C:\Windows\System32\x.dll", @"C:\Windows"));

    sealed class CountingElevated : IElevatedRunner
    {
        public int Runs;
        public Task<CommandResult> RunAsync(PrivilegedCommand command, CancellationToken ct = default) { Runs++; return Task.FromResult(new CommandResult(0, "", "")); }
    }

    [Fact]
    public async Task RegistrarRefusesListsOutsideTheDataFolder()
    {
        using var m = new TempMachine();
        var elevated = new CountingElevated();
        var reg = new MemoryRegistry();
        reg.Key(RegHive.LocalMachine, PendingRenameOps.KeyPath, RegView.Registry64, new Dictionary<string, object?> { [PendingRenameOps.ValueName] = new[] { @"\??\C:\x", "" } });
        var r = new RebootDeleteRegistrar(elevated, reg, HelperArgs.DefaultExe, Path.Combine(m.Root, "work"));
        Assert.Single(r.ReadScheduled());
        var err = await r.ScheduleAsync([Path.Combine(m.Env.LocalAppData, "x")]);
        Assert.NotNull(err);
        Assert.Equal(0, elevated.Runs);
        Assert.Empty(Directory.EnumerateFiles(Path.Combine(m.Root, "work"))); // the list file is cleaned up
    }
}

/// <summary>The new elevated commands only run CleanAnalog's own helper with checked arguments.</summary>
public class HelperCommandTests
{
    static string Data(params string[] p) => Path.Combine([HelperArgs.DefaultDataDir, .. p]);
    const string Event = "CleanAnalog-Trace-0123456789abcdef0123456789abcdef";
    const string Sid = "S-1-5-21-1111111111-2222222222-3333333333-1001";

    [Fact]
    public void BuildsTheTracerCommand()
    {
        var c = PrivilegedCommand.StartInstallTracer(HelperArgs.DefaultExe, Data("uninstaller", "traces", "t.jsonl"), Event, Sid, 1234);
        Assert.Equal("install-tracer", c.Id);
        Assert.Equal(Path.GetFullPath(HelperArgs.DefaultExe), c.FileName);
        Assert.Equal(["trace", "--out", Data("uninstaller", "traces", "t.jsonl"), "--stop", Event, "--sid", Sid, "--app-pid", "1234"], c.Args);
    }

    [Theory]
    [InlineData(@"C:\Windows\System32\cmd.exe")]
    [InlineData(@"C:\Temp\CleanAnalog.Tracer.exe")]
    [InlineData(@"\\server\share\CleanAnalog.Tracer.exe")]
    [InlineData("CleanAnalog.Tracer.exe")]
    public void RefusesAnyOtherHelper(string exe)
    {
        Assert.Throws<ArgumentException>(() => PrivilegedCommand.StartInstallTracer(exe, Data("t.jsonl"), Event, Sid, 1234));
        Assert.Throws<ArgumentException>(() => PrivilegedCommand.ScheduleDeleteAtRestart(exe, Data("l.json")));
        Assert.Throws<ArgumentException>(() => PrivilegedCommand.CancelDeleteAtRestart(exe, Data("l.json")));
    }

    [Fact]
    public void RefusesFilesOutsideTheDataFolder()
    {
        var exe = HelperArgs.DefaultExe;
        foreach (var bad in new[] { @"C:\Temp\t.jsonl", Data("..", "t.jsonl"), Data("t.txt"), Data("t.jsonl") + "\"x", Data() + ".jsonl", @"\\srv\CleanAnalog\t.jsonl", Data("a:b.jsonl") })
            Assert.Throws<ArgumentException>(() => PrivilegedCommand.StartInstallTracer(exe, bad, Event, Sid, 1234));
        Assert.Throws<ArgumentException>(() => PrivilegedCommand.ScheduleDeleteAtRestart(exe, Data("list.jsonl")));
        Assert.Throws<ArgumentException>(() => PrivilegedCommand.CancelDeleteAtRestart(exe, @"C:\Temp\list.json"));
        var ok = PrivilegedCommand.CancelDeleteAtRestart(exe, Data("uninstaller", "work", "reboot-1.json"));
        Assert.Equal(["pending-remove", "--list", Data("uninstaller", "work", "reboot-1.json")], ok.Args);
        Assert.Equal("reboot-delete-add", PrivilegedCommand.ScheduleDeleteAtRestart(exe, Data("l.json")).Id);
    }

    [Theory]
    [InlineData("CleanAnalog-Trace-xyz", Sid, 1234)]
    [InlineData("Global\\CleanAnalog-Trace-0123456789abcdef0123456789abcdef", Sid, 1234)]
    [InlineData(Event, "S-1-5-21 & calc", 1234)]
    [InlineData(Event, "administrator", 1234)]
    [InlineData(Event, Sid, 4)]
    [InlineData(Event, Sid, 0)]
    public void RefusesBadEventsUsersAndProcesses(string ev, string sid, int pid) =>
        Assert.Throws<ArgumentException>(() => PrivilegedCommand.StartInstallTracer(HelperArgs.DefaultExe, Data("t.jsonl"), ev, sid, pid));
}

/// <summary>Values added to existing keys are removed one by one, backed up, and put back by Undo.</summary>
public class RegistryValueRemovalTests
{
    const string Run = @"Software\Microsoft\Windows\CurrentVersion\Run";

    static AppTrace ValueTrace(RegHive hive, string path, string name, RegView view = RegView.Default) => new()
    {
        Kind = TraceKind.RegistryValue, Target = TraceScanner.ValueTarget(RegKeyRef.Of(hive, path, view), name), Name = name, Reason = "test",
        Confidence = TraceConfidence.High, Key = RegKeyRef.Of(hive, path, view), ValueName = name, RequiresAdmin = hive == RegHive.LocalMachine, Tracked = true,
    };

    sealed class NoVolume : IVolumeInfo { public long? FreeBytes(string path) => null; }

    static TraceActions Actions(TempMachine m, MemoryRegistry reg, IElevatedRunner elevated, Func<string, bool>? inUse = null)
    {
        var journal = new OperationJournal(Path.Combine(m.Root, "ops.jsonl"));
        var remover = new SafeRemover(new FolderRecycleBin(Path.Combine(m.Root, "Bin")), new FileDeleter(), new NoVolume(), journal, () => new SafetyPolicy(m.Env));
        return new TraceActions
        {
            Registry = reg, Elevated = elevated, Commands = new FakeTasks(), Env = m.Env,
            RemoveFiles = (items, req) => remover.RemoveAsync(items, req),
            RecycleProgramFolder = (f, ct) => Task.FromResult<string?>(null),
            Policy = () => new SafetyPolicy(m.Env),
            BackupRoot = Path.Combine(m.Root, "backups"),
            InUse = inUse,
        };
    }

    [Fact]
    public async Task RemovesOnlyTheTrackedValuesAndUndoPutsThemBack()
    {
        using var m = new TempMachine();
        var reg = new MemoryRegistry();
        reg.Key(RegHive.CurrentUser, Run, values: new Dictionary<string, object?> { ["VendorTray"] = "\"C:\\v\\tray.exe\"", ["OneDrive"] = "od.exe" });
        reg.Key(RegHive.LocalMachine, @"SOFTWARE\Classes\.txt\OpenWithProgids", RegView.Registry64, new Dictionary<string, object?> { ["Vendor.txt"] = "", ["txtfile"] = "" });
        var elevated = new FakeElevated(reg);
        var remover = new TraceRemover(Actions(m, reg, elevated));
        var traces = new[]
        {
            ValueTrace(RegHive.CurrentUser, Run, "VendorTray"),
            ValueTrace(RegHive.LocalMachine, @"SOFTWARE\Classes\.txt\OpenWithProgids", "Vendor.txt", RegView.Registry64),
            ValueTrace(RegHive.LocalMachine, @"SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon", "Shell", RegView.Registry64),
        };

        var dry = await remover.RemoveAsync(traces, dryRun: true, "t");
        Assert.True(dry.DryRun);
        Assert.Empty(elevated.Ran);
        Assert.True(reg.Values(RegHive.CurrentUser, Run)!.ContainsKey("VendorTray"));

        var report = await remover.RemoveAsync(traces, dryRun: false, "t");
        Assert.True(report.Outcomes.Single(o => o.Trace.ValueName == "VendorTray").Done);
        Assert.True(report.Outcomes.Single(o => o.Trace.ValueName == "Vendor.txt").Done);
        Assert.StartsWith("Protected", report.Outcomes.Single(o => o.Trace.ValueName == "Shell").Error);
        var run = reg.Values(RegHive.CurrentUser, Run)!;
        Assert.False(run.ContainsKey("VendorTray"));
        Assert.True(run.ContainsKey("OneDrive"));
        var progids = reg.Values(RegHive.LocalMachine, @"SOFTWARE\Classes\.txt\OpenWithProgids", RegView.Registry64)!;
        Assert.False(progids.ContainsKey("Vendor.txt"));
        Assert.True(progids.ContainsKey("txtfile"));
        Assert.Single(elevated.Ran, c => c.Id == "reg-import");
        var userBackup = File.ReadAllText(Path.Combine(report.Undo!.Folder, "values-user.reg"));
        Assert.Contains("\"VendorTray\"", userBackup);
        Assert.DoesNotContain("OneDrive", userBackup);

        var (restored, errors) = await remover.UndoAsync(report.Undo);
        Assert.Empty(errors);
        Assert.Equal(2, restored);
        Assert.Equal("\"C:\\v\\tray.exe\"", reg.Values(RegHive.CurrentUser, Run)!.Str("VendorTray"));
        Assert.True(reg.Values(RegHive.LocalMachine, @"SOFTWARE\Classes\.txt\OpenWithProgids", RegView.Registry64)!.ContainsKey("Vendor.txt"));
    }

    [Fact]
    public async Task ValuesInsideASelectedKeyGoWithTheKey()
    {
        using var m = new TempMachine();
        var reg = new MemoryRegistry();
        reg.Key(RegHive.CurrentUser, @"Software\Vendor", values: new Dictionary<string, object?> { ["a"] = "1" });
        var key = new AppTrace
        {
            Kind = TraceKind.RegistryKey, Target = @"HKCU\Software\Vendor", Name = "Vendor", Reason = "t", Confidence = TraceConfidence.High,
            Key = RegKeyRef.Of(RegHive.CurrentUser, @"Software\Vendor"),
        };
        var report = await new TraceRemover(Actions(m, reg, new FakeElevated(reg))).RemoveAsync([key, ValueTrace(RegHive.CurrentUser, @"Software\Vendor", "a")], false, "t");
        Assert.Single(report.Outcomes);
        Assert.Null(reg.Values(RegHive.CurrentUser, @"Software\Vendor"));
    }

    [Fact]
    public async Task FilesInUseAreReportedNotMoved()
    {
        using var m = new TempMachine();
        var reg = new MemoryRegistry();
        var file = m.File(Path.Combine(m.Env.RoamingAppData, "Vendor", "locked.db"));
        var t = new AppTrace
        {
            Kind = TraceKind.File, Target = file, Name = "locked.db", Reason = "t", Confidence = TraceConfidence.High,
            Item = new ScanItem { Path = file, ModuleId = "uninstaller", CategoryId = "tracked", Risk = Risk.Review, Reason = "t", Tag = "high" }.Normalized(),
        };
        var report = await new TraceRemover(Actions(m, reg, new FakeElevated(reg), inUse: p => p == file)).RemoveAsync([t], false, "t");
        var o = Assert.Single(report.Outcomes);
        Assert.True(TraceRemover.IsInUse(o));
        Assert.True(File.Exists(file));
    }

    [Fact]
    public void RegFileExportsAndDeletesSingleValues()
    {
        var reg = new MemoryRegistry();
        reg.Key(RegHive.CurrentUser, @"Software\X", values: new Dictionary<string, object?> { ["a"] = "1", ["b"] = 2, [""] = "def" });
        var k = RegKeyRef.Of(RegHive.CurrentUser, @"Software\X");
        var text = RegFile.ExportValues(reg, [(k, "a"), (k, ""), (k, "missing")])!;
        Assert.Contains("\"a\"=\"1\"", text);
        Assert.Contains("@=\"def\"", text);
        Assert.DoesNotContain("\"b\"", text);
        Assert.Null(RegFile.ExportValues(reg, [(k, "missing")]));

        var script = RegFile.DeleteValuesScript([(k, "a"), (k, "")]);
        Assert.Contains("\"a\"=-", script);
        Assert.Contains("@=-", script);
        RegFile.Apply(reg, RegFile.Parse(script), _ => true);
        var left = reg.Values(RegHive.CurrentUser, @"Software\X")!;
        Assert.Equal(["b"], left.Keys);

        // Deleting values never creates a key that is missing.
        var gone = RegKeyRef.Of(RegHive.CurrentUser, @"Software\Gone");
        RegFile.Apply(reg, RegFile.Parse(RegFile.DeleteValuesScript([(gone, "x")])), _ => true);
        Assert.Null(reg.Values(RegHive.CurrentUser, @"Software\Gone"));
    }
}
