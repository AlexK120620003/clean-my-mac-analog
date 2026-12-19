using CleanAnalog.Core.Apps;
using CleanAnalog.Core.FileSystem;
using CleanAnalog.Core.Journal;
using CleanAnalog.Core.Removal;
using CleanAnalog.Core.Safety;
using CleanAnalog.Core.Services;
using CleanAnalog.Core.Startup;

namespace CleanAnalog.Core.Tests;

public class RegistryProtectionTests
{
    static string? Lm(string p) => RegistryProtection.Check(RegHive.LocalMachine, p);
    static string? Cu(string p) => RegistryProtection.Check(RegHive.CurrentUser, p);

    [Theory]
    [InlineData(@"SYSTEM\CurrentControlSet\Services\ZoomCptService")]
    [InlineData(@"SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy\FirewallRules")]
    [InlineData(@"SOFTWARE")]
    [InlineData(@"SOFTWARE\WOW6432Node")]
    [InlineData(@"SOFTWARE\Microsoft")]
    [InlineData(@"SOFTWARE\Microsoft\Office")]
    [InlineData(@"SOFTWARE\Microsoft\Windows\CurrentVersion\Run")]
    [InlineData(@"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall")]
    [InlineData(@"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\KB5034441")]
    [InlineData(@"SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\explorer.exe")]
    [InlineData(@"SOFTWARE\Classes")]
    [InlineData(@"SOFTWARE\Classes\.mp4")]
    [InlineData(@"SOFTWARE\Classes\.mp4\OpenWithProgids")]
    [InlineData(@"SOFTWARE\Classes\*")]
    [InlineData(@"SOFTWARE\Classes\Directory\shell\open")]
    [InlineData(@"SOFTWARE\Classes\Directory\shell")]
    [InlineData(@"SOFTWARE\Classes\*\shellex\ContextMenuHandlers\Open With")]
    [InlineData(@"SOFTWARE\Classes\CLSID")]
    [InlineData(@"SOFTWARE\Classes\CLSID\{00021401-0000-0000-C000-000000000046}")]
    [InlineData(@"SOFTWARE\Classes\Interface\{12345678-1234-1234-1234-123456789ABC}")]
    [InlineData(@"SOFTWARE\Classes\exefile")]
    [InlineData(@"SOFTWARE\Classes\Microsoft.PowerShellScript.1")]
    [InlineData(@"SOFTWARE\Classes\VLC.mp4\shell")]
    [InlineData(@"SOFTWARE\Policies\Vendor")]
    [InlineData(@"SOFTWARE\Google")]
    [InlineData(@"SOFTWARE\WOW6432Node\Adobe")]
    [InlineData(@"SOFTWARE\Intel\Display")]
    [InlineData(@"SOFTWARE\Windows")]
    [InlineData(@"SOFTWARE\..\SYSTEM")]
    public void ProtectsMachineKeys(string path) => Assert.NotNull(Lm(path));

    [Theory]
    [InlineData(@"Control Panel\Desktop")]
    [InlineData(@"Environment")]
    [InlineData(@"Software\Microsoft\Windows\CurrentVersion\Explorer")]
    [InlineData(@"Software")]
    public void ProtectsUserKeys(string path) => Assert.NotNull(Cu(path));

    [Theory]
    [InlineData(@"SOFTWARE\VideoLAN")]
    [InlineData(@"SOFTWARE\VideoLAN\VLC")]
    [InlineData(@"SOFTWARE\WOW6432Node\Zoom Video Communications\Zoom")]
    [InlineData(@"SOFTWARE\Google\Chrome")]
    [InlineData(@"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\VLC media player")]
    [InlineData(@"SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\{8D4A7E31-6C2B-4F0E-9A51-2B7C3D4E5F60}")]
    [InlineData(@"SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\vlc.exe")]
    [InlineData(@"SOFTWARE\Classes\VLC.mp4")]
    [InlineData(@"SOFTWARE\Classes\Directory\shell\AddToPlaylistVLC")]
    [InlineData(@"SOFTWARE\Classes\Directory\Background\shell\VSCode")]
    [InlineData(@"SOFTWARE\Classes\*\shellex\ContextMenuHandlers\7-Zip")]
    [InlineData(@"SOFTWARE\Classes\CLSID\{23170F69-40C1-278A-1000-000100020000}")]
    [InlineData(@"SOFTWARE\Classes\Applications\vlc.exe")]
    public void AllowsAProgramsOwnKeys(string path) => Assert.Null(Lm(path));

    [Fact]
    public void UserKeysFollowTheSameRules()
    {
        Assert.Null(Cu(@"Software\Zoom"));
        Assert.Null(Cu(@"Software\Classes\zoommtg"));
        Assert.NotNull(Cu(@"Software\Classes\.zoom"));
        Assert.NotNull(Cu(@"Software\Microsoft\Windows\CurrentVersion\Run"));
    }
}

public class RegKeyRefTests
{
    [Fact]
    public void ThirtyTwoBitViewIsSpelledWithWow6432Node()
    {
        var k = RegKeyRef.Of(RegHive.LocalMachine, @"SOFTWARE\Zoom Video Communications", RegView.Registry32);
        Assert.Equal(@"SOFTWARE\WOW6432Node\Zoom Video Communications", k.CanonicalPath);
        Assert.Equal(@"HKEY_LOCAL_MACHINE\SOFTWARE\WOW6432Node\Zoom Video Communications", k.RegFileName);
        var back = RegKeyRef.Parse(k.RegFileName)!;
        Assert.Equal(RegView.Registry32, back.View);
        Assert.Equal(@"SOFTWARE\Zoom Video Communications", back.Path);
        Assert.Equal(k, back);
        Assert.True(RegKeyRef.Of(RegHive.LocalMachine, @"SOFTWARE\Zoom Video Communications", RegView.Registry32)
            .Contains(RegKeyRef.Parse(@"HKLM\SOFTWARE\WOW6432Node\Zoom Video Communications\Zoom")!));
        Assert.Null(RegKeyRef.Parse(@"HKEY_USERS\S-1-5-18\Software"));
    }
}

public class RegFileTests
{
    [Fact]
    public void ExportParseAndRestoreRoundTrip()
    {
        var reg = new MemoryRegistry();
        var key = RegKeyRef.Of(RegHive.CurrentUser, @"Software\Demo App");
        reg.SetValue(key.Hive, key.Path, new RegValue("", RegKind.String, "default \"quoted\" C:\\path"));
        reg.SetValue(key.Hive, key.Path, new RegValue("Expand", RegKind.ExpandString, @"%ProgramFiles%\Demo"));
        reg.SetValue(key.Hive, key.Path, new RegValue("Multi", RegKind.MultiString, new[] { "one", "two" }));
        reg.SetValue(key.Hive, key.Path, new RegValue("Count", RegKind.DWord, -2));
        reg.SetValue(key.Hive, key.Path, new RegValue("Big", RegKind.QWord, 1L << 40));
        reg.SetValue(key.Hive, key.Path, new RegValue("Blob", RegKind.Binary, new byte[] { 1, 2, 255 }));
        reg.SetValue(key.Hive, key.Path, new RegValue("Lines", RegKind.String, "a\r\nb"));
        reg.SetValue(key.Hive, key.Path + @"\Sub\Deeper", new RegValue("x", RegKind.String, "y"));

        var text = RegFile.Export(reg, key)!;
        Assert.StartsWith(RegFile.Header, text);
        Assert.Contains(@"[HKEY_CURRENT_USER\Software\Demo App\Sub\Deeper]", text);

        reg.DeleteKeyTree(key.Hive, key.Path);
        Assert.Null(reg.Values(key.Hive, key.Path));

        RegFile.Apply(reg, RegFile.Parse(text), k => k.Hive == RegHive.CurrentUser);
        var v = reg.RawValues(key.Hive, key.Path)!.ToDictionary(x => x.Name);
        Assert.Equal("default \"quoted\" C:\\path", v[""].Data);
        Assert.Equal(RegKind.ExpandString, v["Expand"].Kind);
        Assert.Equal(@"%ProgramFiles%\Demo", v["Expand"].Data);
        Assert.Equal(new[] { "one", "two" }, (string[])v["Multi"].Data!);
        Assert.Equal(-2, v["Count"].Data);
        Assert.Equal(1L << 40, v["Big"].Data);
        Assert.Equal(new byte[] { 1, 2, 255 }, (byte[])v["Blob"].Data!);
        Assert.Equal("a\r\nb", v["Lines"].Data);
        Assert.Equal("y", reg.Values(key.Hive, key.Path + @"\Sub\Deeper")!.Str("x"));
    }

    [Fact]
    public void ReadsWrappedHexAndDeletions()
    {
        var text = RegFile.Header + "\r\n\r\n[HKEY_LOCAL_MACHINE\\SOFTWARE\\WOW6432Node\\Vendor]\r\n\"Data\"=hex:01,02,\\\r\n  03,04\r\n\"Gone\"=-\r\n\r\n[-HKEY_CURRENT_USER\\Software\\Old]\r\n";
        var blocks = RegFile.Parse(text);
        Assert.Equal(2, blocks.Count);
        Assert.Equal(RegView.Registry32, blocks[0].Key.View);
        Assert.Equal(new byte[] { 1, 2, 3, 4 }, (byte[])blocks[0].Values[0].Data!);
        Assert.Equal("Gone", blocks[0].DeletedValues[0]);
        Assert.True(blocks[1].Delete);
        Assert.Throws<FormatException>(() => RegFile.Parse("not a reg file"));
    }

    [Fact]
    public void ApplyRefusesKeysOutsideTheFilter()
    {
        var reg = new MemoryRegistry();
        var blocks = RegFile.Parse(RegFile.Header + "\r\n[HKEY_LOCAL_MACHINE\\SOFTWARE\\X]\r\n\"a\"=\"b\"\r\n");
        Assert.Throws<UnauthorizedAccessException>(() => RegFile.Apply(reg, blocks, k => k.Hive == RegHive.CurrentUser));
        Assert.Null(reg.Values(RegHive.LocalMachine, @"SOFTWARE\X", RegView.Registry64));
    }
}

public class SystemTracesTests
{
    [Fact]
    public void ParsesFirewallRules()
    {
        var r = FirewallRule.Parse("{X}", @"v2.33|Action=Allow|Active=TRUE|Dir=In|Protocol=6|LPort=8080|App=C:\Apps\Zoom\Zoom.exe|Name=Zoom|")!;
        Assert.Equal("Zoom", r.Name);
        Assert.Equal(@"C:\Apps\Zoom\Zoom.exe", r.Program);
        Assert.Equal("TCP", r.Protocol);
        Assert.Equal("8080", r.LocalPorts);
        Assert.False(r.IsSystem);
        Assert.True(FirewallRule.Parse("y", @"v2.33|Action=Allow|Dir=In|App=%SystemRoot%\system32\svchost.exe|Name=@FirewallAPI.dll,-25301|")!.IsSystem);
        Assert.Null(FirewallRule.Parse("z", "garbage"));
    }

    [Theory]
    [InlineData("\"C:\\Apps\\Zoom\\CptService.exe\" -user_path \"C:\\Users\\a\"", true)]
    [InlineData("C:\\Apps\\Zoom\\Zoom Helper.exe --bg", true)]
    [InlineData("\\??\\C:\\Apps\\Zoom\\drv.sys", true)]
    [InlineData("C:\\Apps\\Zoom\\Sub Dir\\ext.dll", true)]
    [InlineData("C:\\Apps\\ZoomOther\\x.exe", false)]
    [InlineData("svchost.exe -k netsvcs", false)]
    [InlineData(null, false)]
    public void PointsIntoAFolder(string? cmd, bool expected) => Assert.Equal(expected, PathPointer.PointsInto(cmd, @"C:\Apps\Zoom"));
}

/// <summary>Elevated runner for tests: applies reg import to the fake registry and records everything.</summary>
sealed class FakeElevated(MemoryRegistry reg) : IElevatedRunner
{
    public List<PrivilegedCommand> Ran { get; } = [];
    public int Fail { get; set; } = 0;
    public Task<CommandResult> RunAsync(PrivilegedCommand command, CancellationToken ct = default)
    {
        Ran.Add(command);
        if (Fail != 0) return Task.FromResult(new CommandResult(Fail, "", "denied"));
        if (command.Id == "reg-import") RegFile.Apply(reg, RegFile.Parse(File.ReadAllText(command.Args[1])), _ => true);
        if (command.Id == "firewall-remove") reg.DeleteValue(RegHive.LocalMachine, FirewallRule.RulesPath, "{ZOOM}", RegView.Registry64);
        return Task.FromResult(new CommandResult(0, "", ""));
    }
}

sealed class FakeTasks : ICommandRunner
{
    public Task<CommandResult> RunAsync(string fileName, IReadOnlyList<string> args, TimeSpan? timeout = null, CancellationToken ct = default) =>
        Task.FromResult(args.Contains("/tn")
            ? new CommandResult(0, "<?xml version=\"1.0\"?><Task><Actions><Exec><Command>x</Command></Exec></Actions></Task>", "")
            : new CommandResult(1, "", "no"));
}

public class TraceScanAndRemovalTests
{
    sealed class Links(Dictionary<string, string> map) : IShortcutResolver
    {
        public ShortcutInfo? Resolve(string lnkPath) => map.TryGetValue(lnkPath, out var t) ? new ShortcutInfo(t, null) : null;
    }

    static (InstalledApp App, InstalledApp Other, MemoryRegistry Reg, string Folder, Dictionary<string, string> Links) Machine(TempMachine m)
    {
        var env = m.Env;
        var folder = Path.Combine(env.ProgramFiles, "VideoLAN", "VLC");
        m.File(Path.Combine(folder, "install.log"));
        m.File(Path.Combine(env.RoamingAppData, "vlc", "vlcrc"), 3000, 100);
        var reg = new MemoryRegistry();
        void K(RegHive h, string p, RegView v, params (string, object?)[] kv) => reg.Key(h, p, v, kv.ToDictionary(x => x.Item1, x => x.Item2));
        var exe = Path.Combine(folder, "vlc.exe");
        K(RegHive.LocalMachine, UninstallEntryParser.UninstallPath + @"\VLC media player", RegView.Registry64,
            ("DisplayName", "VLC media player"), ("Publisher", "VideoLAN"), ("InstallLocation", folder), ("UninstallString", $"\"{folder}\\uninstall.exe\""), ("DisplayIcon", exe));
        K(RegHive.CurrentUser, @"Software\VideoLAN\VLC", RegView.Default, ("Lang", "en"));
        K(RegHive.LocalMachine, @"SOFTWARE\VideoLAN\VLC", RegView.Registry64, ("InstallDir", folder));
        K(RegHive.LocalMachine, @"SOFTWARE\Classes\VLC.mp4\shell\open\command", RegView.Registry64, ("", $"\"{exe}\" \"%1\""));
        K(RegHive.LocalMachine, @"SOFTWARE\Classes\.mp4", RegView.Registry64, ("", "VLC.mp4"));
        K(RegHive.LocalMachine, @"SOFTWARE\Classes\Directory\shell\AddToPlaylistVLC\command", RegView.Registry64, ("", $"\"{exe}\" --enqueue \"%1\""));
        K(RegHive.LocalMachine, @"SOFTWARE\Classes\Directory\shell\open\command", RegView.Registry64, ("", Path.Combine(env.Windows, "explorer.exe")));
        K(RegHive.LocalMachine, @"SOFTWARE\Classes\CLSID\{9BE31822-FDAD-461B-AD51-BE1D1C159921}\InprocServer32", RegView.Registry64, ("", Path.Combine(folder, "axvlc.dll")));
        K(RegHive.LocalMachine, @"SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\vlc.exe", RegView.Registry64, ("", exe));
        K(RegHive.LocalMachine, @"SOFTWARE\Microsoft\Windows\CurrentVersion\Run", RegView.Registry64, ("vlc", exe));
        K(RegHive.LocalMachine, FirewallRule.RulesPath, RegView.Registry64, ("{VLC}", $"v2.33|Action=Allow|Dir=In|App={exe}|Name=VLC|"));
        // Another program with its own keys and folder.
        var other = Path.Combine(env.ProgramFiles, "Obsidian");
        K(RegHive.LocalMachine, UninstallEntryParser.UninstallPath + @"\Obsidian", RegView.Registry64,
            ("DisplayName", "Obsidian"), ("Publisher", "Obsidian"), ("InstallLocation", other), ("UninstallString", $"\"{other}\\unins.exe\""));
        K(RegHive.CurrentUser, @"Software\Obsidian", RegView.Default, ("x", 1));
        var desk = m.File(Path.Combine(env.Desktop, "VLC media player.lnk"), 300);
        var links = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase) { [desk] = exe };
        var apps = new AppInventory(reg, null).Read().Apps;
        return (apps.Single(a => a.Name == "VLC media player"), apps.Single(a => a.Name == "Obsidian"), reg, folder, links);
    }

    static TraceSources Sources(TempMachine m, MemoryRegistry reg, Dictionary<string, string> links, string folder) => new()
    {
        Env = m.Env,
        Sizer = new DirectorySizer(new RoundedAllocatedSize()),
        Registry = reg,
        Shortcuts = new Links(links),
        Policy = new SafetyPolicy(m.Env),
        Services =
        [
            new ServiceInfo("VLCHelper", "VLC Helper", "Manual", false, "Stopped", $"\"{folder}\\helper.exe\" -k", null),
            new ServiceInfo("Spooler", "Print Spooler", "Auto", false, "Running", Path.Combine(m.Env.Windows, "System32", "spoolsv.exe"), null),
        ],
        Tasks =
        [
            new TaskInfo(@"\VLC Update", true, true, false, Path.Combine(folder, "vlc-update.exe"), null, null, null, false, null),
            new TaskInfo(@"\Microsoft\Windows\Defrag", true, false, true, Path.Combine(m.Env.Windows, "defrag.exe"), null, null, null, false, null),
        ],
        FirewallRules = FirewallRule.Read(reg),
        Expand = s => m.Env.Expand(s) ?? s,
    };

    [Fact]
    public void FindsEveryKindOfTraceWithReasonsAndConfidence()
    {
        using var m = new TempMachine();
        var (app, other, reg, folder, links) = Machine(m);
        var traces = new TraceScanner(Sources(m, reg, links, folder)).Scan(new TraceRequest { App = app, Others = [other], Forced = true });
        AppTrace T(string target) => traces.SingleOrDefault(t => t.Target.Equals(target, StringComparison.OrdinalIgnoreCase))
            ?? throw new Xunit.Sdk.XunitException($"No trace {target}. Found:\n" + string.Join("\n", traces.Select(t => $"{t.Kind} {t.Target} {t.Confidence} {t.ProtectedReason}")));

        Assert.Equal(TraceConfidence.High, T(@"HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\VLC media player").Confidence);
        Assert.Equal(TraceConfidence.High, T(@"HKLM\SOFTWARE\Classes\VLC.mp4").Confidence);
        Assert.Equal(TraceConfidence.High, T(@"HKLM\SOFTWARE\Classes\Directory\shell\AddToPlaylistVLC").Confidence);
        Assert.Equal(TraceConfidence.High, T(@"HKLM\SOFTWARE\Classes\CLSID\{9BE31822-FDAD-461B-AD51-BE1D1C159921}").Confidence);
        Assert.Equal(TraceConfidence.High, T(@"HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\vlc.exe").Confidence);
        Assert.Contains(traces, t => t.Kind == TraceKind.RegistryKey && t.Target.StartsWith(@"HKCU\Software\VideoLAN", StringComparison.OrdinalIgnoreCase));
        Assert.Equal(TraceKind.Service, T("VLCHelper").Kind);
        Assert.Equal(TraceKind.ScheduledTask, T(@"\VLC Update").Kind);
        Assert.Equal(TraceKind.FirewallRule, T("{VLC}").Kind);
        Assert.Equal(TraceKind.Shortcut, T(Path.Combine(m.Env.Desktop, "VLC media player.lnk")).Kind);
        var install = T(folder);
        Assert.True(install.RequiresAdmin);
        Assert.Null(install.ProtectedReason);
        Assert.Contains(traces, t => t.Target.EndsWith(@"\vlc", StringComparison.OrdinalIgnoreCase) && t.IsFile);
        Assert.All(traces, t => Assert.False(string.IsNullOrWhiteSpace(t.Reason)));

        // Never: shared or Windows things, or another program's keys.
        Assert.DoesNotContain(traces, t => t.Target.Contains(@"Classes\.mp4", StringComparison.OrdinalIgnoreCase));
        Assert.DoesNotContain(traces, t => t.Target.Contains(@"Directory\shell\open", StringComparison.OrdinalIgnoreCase));
        Assert.DoesNotContain(traces, t => t.Target.Contains("Obsidian", StringComparison.OrdinalIgnoreCase));
        Assert.DoesNotContain(traces, t => t.Target is "Spooler" or @"\Microsoft\Windows\Defrag");
        Assert.DoesNotContain(traces, t => t.Target.EndsWith(@"CurrentVersion\Run", StringComparison.OrdinalIgnoreCase));
        // Only High confidence, unprotected traces start selected.
        Assert.All(traces.Where(t => t.SelectedByDefault), t => Assert.True(t.Confidence == TraceConfidence.High && !t.IsProtected));
    }

    [Fact]
    public void PublisherKeySharedWithAnotherProgramIsNotPreselected()
    {
        using var m = new TempMachine();
        var reg = new MemoryRegistry();
        reg.Key(RegHive.CurrentUser, @"Software\JetBrains\PyCharm", values: new Dictionary<string, object?> { ["a"] = 1 });
        reg.Key(RegHive.CurrentUser, @"Software\JetBrains\Rider", values: new Dictionary<string, object?> { ["a"] = 1 });
        var py = new InstalledApp { Id = "HKCU\\py", Name = "PyCharm", Publisher = "JetBrains s.r.o.", UninstallString = "C:\\x\\u.exe", Hive = RegHive.CurrentUser, KeyName = "py" };
        var rider = new InstalledApp { Id = "HKCU\\rd", Name = "Rider", Publisher = "JetBrains s.r.o.", UninstallString = "C:\\y\\u.exe" };
        var src = new TraceSources { Env = m.Env, Sizer = new DirectorySizer(new RoundedAllocatedSize()), Registry = reg, Shortcuts = new Links([]) };
        var traces = new TraceScanner(src).Scan(new TraceRequest { App = py, Others = [rider] });
        Assert.Contains(traces, t => t.Target == @"HKCU\Software\JetBrains\PyCharm" && t.Confidence == TraceConfidence.High);
        Assert.DoesNotContain(traces, t => t.Target == @"HKCU\Software\JetBrains");
        Assert.DoesNotContain(traces, t => t.Target.EndsWith("Rider"));
    }

    [Fact]
    public void ForcedRemovalOfAProgramInASharedNamedFolderFindsWhatPointsIntoIt()
    {
        using var m = new TempMachine();
        var env = m.Env;
        var steam = Path.Combine(env.ProgramFilesX86, "Steam");
        var exe = Path.Combine(steam, "steam.exe");
        m.File(exe, 1000);
        var game = Path.Combine(steam, "steamapps", "common", "Portal 2");
        var gameExe = Path.Combine(game, "portal2.exe");
        m.File(gameExe, 1000);
        var reg = new MemoryRegistry();
        void K(RegHive h, string p, RegView v, params (string, object?)[] kv) => reg.Key(h, p, v, kv.ToDictionary(x => x.Item1, x => x.Item2));
        K(RegHive.LocalMachine, UninstallEntryParser.UninstallPath + @"\Steam", RegView.Registry32,
            ("DisplayName", "Steam"), ("Publisher", "Valve Corporation"), ("InstallLocation", steam), ("UninstallString", $"\"{steam}\\uninstall.exe\""), ("DisplayIcon", exe));
        K(RegHive.LocalMachine, UninstallEntryParser.UninstallPath + @"\Steam App 620", RegView.Registry64,
            ("DisplayName", "Portal 2"), ("Publisher", "Valve"), ("InstallLocation", game), ("UninstallString", $"\"{exe}\" steam://uninstall/620"));
        K(RegHive.CurrentUser, @"Software\Classes\steam\shell\open\command", RegView.Default, ("", $"\"{exe}\" -- \"%1\""));
        var desk = m.File(Path.Combine(env.Desktop, "Steam.lnk"), 300);
        var gameLink = m.File(Path.Combine(env.Desktop, "Portal 2.lnk"), 300);
        var links = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase) { [desk] = exe, [gameLink] = gameExe };
        var apps = new AppInventory(reg, null).Read().Apps;
        var app = apps.Single(a => a.Name == "Steam");
        var portal = apps.Single(a => a.Name == "Portal 2");

        Assert.Null(AppFolder.Of(app, env));
        Assert.Equal(steam, AppFolder.PointerOf(app, env), StringComparer.OrdinalIgnoreCase);

        var src = new TraceSources { Env = env, Sizer = new DirectorySizer(new RoundedAllocatedSize()), Registry = reg, Shortcuts = new Links(links), Policy = new SafetyPolicy(env) };
        var traces = new TraceScanner(src).Scan(new TraceRequest { App = app, Others = [portal], Forced = true });
        string Dump() => string.Join("\n", traces.Select(t => $"{t.Kind} {t.Target} {t.Confidence} {t.ProtectedReason}"));

        Assert.True(traces.Any(t => t.Kind == TraceKind.Shortcut && t.Target.Equals(desk, StringComparison.OrdinalIgnoreCase)), Dump());
        Assert.True(traces.Any(t => t.Target.Equals(@"HKCU\Software\Classes\steam", StringComparison.OrdinalIgnoreCase)), Dump());
        // The folder itself is listed, protected, and never selected.
        var folder = traces.Single(t => t.Kind == TraceKind.Folder && t.Target.Equals(steam, StringComparison.OrdinalIgnoreCase));
        Assert.True(folder.IsProtected);
        Assert.False(folder.SelectedByDefault);
        // A game installed inside it belongs to the game.
        Assert.DoesNotContain(traces, t => t.Target.Equals(gameLink, StringComparison.OrdinalIgnoreCase));
        Assert.DoesNotContain(traces, t => t.Target.Contains("Steam App 620", StringComparison.OrdinalIgnoreCase));
    }

    [Fact]
    public void PointerFolderNeedsTheProgramsOwnFilesInIt()
    {
        using var m = new TempMachine();
        var env = m.Env;
        var google = Path.Combine(env.ProgramFiles, "Google");
        // A vendor folder as InstallLocation, with the program deeper inside: never a pointer folder.
        var app = new InstalledApp { Id = "g", Name = "Google Thing", InstallLocation = google, UninstallString = $"\"{google}\\Thing\\1.0\\setup.exe\" --uninstall" };
        Assert.Null(AppFolder.PointerOf(app, env));
        Assert.Null(AppFolder.PointerOf(new InstalledApp { Id = "pf", Name = "X", InstallLocation = env.ProgramFiles, UninstallString = $"\"{env.ProgramFiles}\\u.exe\"" }, env));
        Assert.Null(AppFolder.PointerOf(new InstalledApp { Id = "cf", Name = "X", InstallLocation = Path.Combine(env.ProgramFiles, "Common Files", "Steam"), UninstallString = $"\"{env.ProgramFiles}\\Common Files\\Steam\\u.exe\"" }, env));
        Assert.Null(AppFolder.PointerOf(new InstalledApp { Id = "w", Name = "X", InstallLocation = Path.Combine(env.Windows, "Steam"), UninstallString = $"\"{env.Windows}\\Steam\\u.exe\"" }, env));
    }

    static TraceActions Actions(TempMachine m, MemoryRegistry reg, FakeElevated elevated)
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
        };
    }

    sealed class NoVolume : IVolumeInfo { public long? FreeBytes(string path) => null; }

    [Fact]
    public async Task RemovesWithRegBackupsAndUndoPutsThemBack()
    {
        using var m = new TempMachine();
        var (app, other, reg, folder, links) = Machine(m);
        var traces = new TraceScanner(Sources(m, reg, links, folder)).Scan(new TraceRequest { App = app, Others = [other], Forced = true });
        var pick = traces.Where(t => t.Kind is TraceKind.RegistryKey or TraceKind.FirewallRule or TraceKind.ScheduledTask && !t.IsProtected).ToList();
        var elevated = new FakeElevated(reg);
        var remover = new TraceRemover(Actions(m, reg, elevated));

        // Dry run: reports, changes nothing.
        var dry = await remover.RemoveAsync(pick, dryRun: true, "t");
        Assert.True(dry.DryRun);
        Assert.Empty(elevated.Ran);
        Assert.NotNull(reg.Values(RegHive.CurrentUser, @"Software\VideoLAN\VLC"));

        var report = await remover.RemoveAsync(pick, dryRun: false, "t");
        Assert.All(report.Outcomes, o => Assert.True(o.Done, o.Trace.Target + ": " + o.Error));
        Assert.Null(reg.Values(RegHive.CurrentUser, @"Software\VideoLAN\VLC"));
        Assert.Null(reg.Values(RegHive.LocalMachine, @"SOFTWARE\Classes\VLC.mp4", RegView.Registry64));
        Assert.NotNull(reg.Values(RegHive.LocalMachine, @"SOFTWARE\Classes\.mp4", RegView.Registry64));
        // Machine keys go in one elevated reg import; task and rule by their own commands.
        Assert.Single(elevated.Ran, c => c.Id == "reg-import");
        Assert.Contains(elevated.Ran, c => c.Id == "task-delete");
        Assert.True(File.Exists(Path.Combine(report.Undo!.Folder, "registry-user.reg")));
        Assert.True(File.Exists(Path.Combine(report.Undo.Folder, "registry-machine.reg")));
        Assert.True(report.CanUndo);

        var (restored, errors) = await remover.UndoAsync(report.Undo);
        Assert.Empty(errors);
        Assert.True(restored >= 3);
        Assert.Equal("en", reg.Values(RegHive.CurrentUser, @"Software\VideoLAN\VLC")!.Str("Lang"));
        Assert.NotNull(reg.Values(RegHive.LocalMachine, @"SOFTWARE\Classes\VLC.mp4\shell\open\command", RegView.Registry64));
        Assert.Contains(elevated.Ran, c => c.Id == "task-create");
        Assert.Contains(elevated.Ran, c => c.Id == "firewall-add");
        Assert.NotNull(TraceRemover.LoadManifest(report.Undo.Folder));
    }

    [Fact]
    public async Task ProtectedTracesAreNeverRemovedEvenIfSelected()
    {
        using var m = new TempMachine();
        var reg = new MemoryRegistry();
        reg.Key(RegHive.LocalMachine, @"SYSTEM\CurrentControlSet\Services\X", RegView.Registry64, new Dictionary<string, object?> { ["a"] = 1 });
        reg.Key(RegHive.CurrentUser, @"Software\Classes\.txt", values: new Dictionary<string, object?> { [""] = "txtfile" });
        var elevated = new FakeElevated(reg);
        AppTrace Key(RegHive h, string p, RegView v) => new()
        {
            Kind = TraceKind.RegistryKey, Target = p, Name = p, Reason = "test", Confidence = TraceConfidence.High, Key = RegKeyRef.Of(h, p, v),
        };
        // ProtectedReason deliberately left empty: the hard list is checked again at removal.
        var report = await new TraceRemover(Actions(m, reg, elevated)).RemoveAsync(
            [Key(RegHive.LocalMachine, @"SYSTEM\CurrentControlSet\Services\X", RegView.Registry64), Key(RegHive.CurrentUser, @"Software\Classes\.txt", RegView.Default)], false, "t");
        Assert.All(report.Outcomes, o => Assert.False(o.Done));
        Assert.Empty(elevated.Ran);
        Assert.NotNull(reg.Values(RegHive.LocalMachine, @"SYSTEM\CurrentControlSet\Services\X", RegView.Registry64));
        Assert.NotNull(reg.Values(RegHive.CurrentUser, @"Software\Classes\.txt"));
    }

    [Fact]
    public async Task CancelledAdminPromptLeavesMachineKeysAndSaysSo()
    {
        using var m = new TempMachine();
        var (app, other, reg, folder, links) = Machine(m);
        var traces = new TraceScanner(Sources(m, reg, links, folder)).Scan(new TraceRequest { App = app, Others = [other] });
        var machine = traces.Where(t => t.Kind == TraceKind.RegistryKey && t.Key!.Hive == RegHive.LocalMachine && !t.IsProtected).ToList();
        var elevated = new FakeElevated(reg) { Fail = 1223 };
        var report = await new TraceRemover(Actions(m, reg, elevated)).RemoveAsync(machine, false, "t");
        Assert.All(report.Outcomes, o => Assert.Contains("cancelled", o.Error!));
        Assert.NotNull(reg.Values(RegHive.LocalMachine, @"SOFTWARE\VideoLAN\VLC", RegView.Registry64));
    }
}

public class InstallTrackerTests
{
    [Fact]
    public void DiffKeepsOnlyNewTopLevelThingsAndSkipsNoise()
    {
        using var m = new TempMachine();
        var env = m.Env;
        var reg = new MemoryRegistry();
        reg.Key(RegHive.CurrentUser, @"Software\Existing\App", values: new Dictionary<string, object?> { ["a"] = 1 });
        m.File(Path.Combine(env.RoamingAppData, "Existing", "x.ini"));
        InstallTracker.Sources Src(IReadOnlyList<string> services) => new(env, reg, services, [], []);
        var before = InstallTracker.Take(Src(["Spooler"]));

        m.File(Path.Combine(env.ProgramFiles, "NewApp", "bin", "newapp.exe"));
        m.File(Path.Combine(env.RoamingAppData, "NewApp", "settings.ini"));
        m.File(Path.Combine(env.RoamingAppData, "Existing", "more.ini"));           // a change inside an old folder: not new
        m.File(Path.Combine(env.LocalAppData, "Temp", "setup123", "x.tmp"));       // noise
        m.File(Path.Combine(env.RoamingAppData, "Microsoft", "Windows", "Recent", "a.lnk")); // noise
        m.File(Path.Combine(env.Desktop, "NewApp.lnk"));
        reg.Key(RegHive.CurrentUser, @"Software\NewApp\Settings", values: new Dictionary<string, object?> { ["a"] = 1 });
        reg.Key(RegHive.CurrentUser, @"Software\Microsoft\Windows\CurrentVersion\Explorer\RecentDocs", values: new Dictionary<string, object?> { ["a"] = 1 });
        reg.Key(RegHive.LocalMachine, UninstallEntryParser.UninstallPath + @"\NewApp", RegView.Registry64, new Dictionary<string, object?>
        {
            ["DisplayName"] = "New App", ["UninstallString"] = $"\"{Path.Combine(env.ProgramFiles, "NewApp", "unins.exe")}\"",
        });
        var after = InstallTracker.Take(Src(["Spooler", "NewAppSvc"]));
        var diff = InstallTracker.Diff(before, after, env);

        Assert.Contains(Path.Combine(env.ProgramFiles, "NewApp"), diff.AddedPaths);
        Assert.DoesNotContain(Path.Combine(env.ProgramFiles, "NewApp", "bin"), diff.AddedPaths);
        Assert.Contains(Path.Combine(env.RoamingAppData, "NewApp"), diff.AddedPaths);
        Assert.Contains(Path.Combine(env.Desktop, "NewApp.lnk"), diff.AddedPaths);
        Assert.DoesNotContain(diff.AddedPaths, p => p[m.Root.Length..].Contains("Temp") || p.Contains("Microsoft") || p.Contains("Existing"));
        Assert.Contains(@"HKCU\Software\NewApp", diff.AddedKeys);
        Assert.Contains(@"HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\NewApp", diff.AddedKeys);
        Assert.DoesNotContain(diff.AddedKeys, k => k.Contains("Explorer"));
        Assert.Equal(["NewAppSvc"], diff.AddedServices);
        Assert.Equal(["HKLM64\\NewApp"], diff.NewPrograms);
    }

    [Fact]
    public void TrackedInstallsRoundTripAndFeedTheTraceScan()
    {
        using var m = new TempMachine();
        var store = new TrackedInstallStore(Path.Combine(m.Root, "tracked"));
        var folder = Path.Combine(m.Env.ProgramData, "Odd Name Co");
        m.File(Path.Combine(folder, "cache.bin"));
        var diff = new InstallDiff { AddedPaths = [folder], AddedKeys = [@"HKCU\Software\Odd Name Co"] };
        store.Save(new TrackedInstall { AppId = "HKLM64\\{GUID}", Name = "Thing", Diff = diff });
        var back = store.Load("HKLM64\\{GUID}")!;
        Assert.Equal(diff.AddedPaths, back.Diff.AddedPaths);
        Assert.Single(store.All());

        var reg = new MemoryRegistry();
        reg.Key(RegHive.CurrentUser, @"Software\Odd Name Co", values: new Dictionary<string, object?> { ["a"] = 1 });
        var app = new InstalledApp { Id = "HKLM64\\{GUID}", Name = "Thing", UninstallString = "C:\\nowhere\\u.exe" };
        var src = new TraceSources { Env = m.Env, Sizer = new DirectorySizer(new RoundedAllocatedSize()), Registry = reg, Shortcuts = new NoLinks(), Policy = new SafetyPolicy(m.Env) };
        var traces = new TraceScanner(src).Scan(new TraceRequest { App = app, Tracked = back.Diff });
        // Names do not match at all; only the tracked record ties these to the program.
        Assert.Contains(traces, t => t.Tracked && t.Target == folder && t.SelectedByDefault);
        Assert.Contains(traces, t => t.Tracked && t.Target == @"HKCU\Software\Odd Name Co");
        store.Forget(app.Id);
        Assert.Null(store.Load(app.Id));
    }

    sealed class NoLinks : IShortcutResolver { public ShortcutInfo? Resolve(string lnkPath) => null; }
}

public class ForcedUninstallTests
{
    [Fact]
    public void PlansForBrokenAndRefusesWindowsParts()
    {
        using var m = new TempMachine();
        var folder = Path.Combine(m.Env.ProgramFilesX86, "Corel", "PaintShop Trial");
        var broken = new InstalledApp { Id = "a", Name = "PaintShop Trial", Publisher = "Corel", UninstallString = $"\"{folder}\\uninstall.exe\"" };
        var plan = ForcedUninstall.Plan(broken, m.Env, _ => false);
        Assert.True(plan.Allowed);
        Assert.Equal(ForcedReason.UninstallerMissing, plan.Reason);
        Assert.Equal(folder, plan.Folder);
        Assert.False(plan.RunsUninstaller);
        Assert.Contains(plan.Steps, s => s.Contains("Does not run"));

        var none = new InstalledApp { Id = "b", Name = "Thing", InstallLocation = Path.Combine(m.Env.ProgramFiles, "Thing") };
        Assert.Equal(ForcedReason.NoUninstaller, ForcedUninstall.Plan(none, m.Env, _ => true).Reason);

        var works = broken with { Id = "c" };
        var p2 = ForcedUninstall.Plan(works, m.Env, _ => true);
        Assert.Equal(ForcedReason.UserChoice, p2.Reason);
        Assert.Contains(p2.Warnings, w => w.Contains("still works"));
        Assert.Equal(ForcedReason.UninstallerFailed, ForcedUninstall.Plan(works, m.Env, _ => true, uninstallerFailed: true).Reason);

        Assert.False(ForcedUninstall.Plan(new InstalledApp { Id = "s", Name = "Spotify", Source = AppSource.Store }, m.Env, _ => true).Allowed);
        Assert.False(ForcedUninstall.Plan(new InstalledApp { Id = "w", Name = "Microsoft Edge", Publisher = "Microsoft Corporation", Source = AppSource.System }, m.Env, _ => true).Allowed);
        var shared = AppProtection.Apply(new InstalledApp { Id = "v", Name = "Microsoft Visual C++ 2015 Redistributable", Publisher = "Microsoft Corporation", UninstallString = "C:\\x.exe" });
        Assert.False(ForcedUninstall.Plan(shared, m.Env, _ => true).Allowed);
    }

    [Fact]
    public void BroadFoldersAreNeverTheAppFolder()
    {
        using var m = new TempMachine();
        var env = m.Env;
        Assert.Null(AppFolder.Of(new InstalledApp { Id = "a", Name = "X", InstallLocation = env.ProgramFiles }, env));
        Assert.Null(AppFolder.Of(new InstalledApp { Id = "a", Name = "X", InstallLocation = Path.Combine(env.ProgramFiles, "Common Files", "X") }, env));
        Assert.Null(AppFolder.Of(new InstalledApp { Id = "a", Name = "X", UninstallString = Path.Combine(env.Windows, "System32", "x.exe") }, env));
        Assert.Null(AppFolder.Of(new InstalledApp { Id = "a", Name = "X", UninstallString = $"\"{Path.Combine(env.ProgramData, "Package Cache", "{1}", "setup.exe")}\" /u" }, env));
        Assert.Equal(Path.Combine(env.LocalAppData, "Programs", "Thing"),
            AppFolder.Of(new InstalledApp { Id = "a", Name = "X", UninstallString = $"\"{Path.Combine(env.LocalAppData, "Programs", "Thing", "Uninstall Thing.exe")}\"" }, env));
    }
}

public class TracePrivilegedCommandTests
{
    [Fact]
    public void ValidatesArguments()
    {
        Assert.Throws<ArgumentException>(() => PrivilegedCommand.ServiceRemove("bad name'; rm"));
        Assert.Throws<ArgumentException>(() => PrivilegedCommand.TaskDelete(@"\Microsoft\Windows\Defrag\ScheduledDefrag"));
        Assert.Throws<ArgumentException>(() => PrivilegedCommand.TaskDelete("NoLeadingSlash"));
        Assert.Throws<ArgumentException>(() => PrivilegedCommand.RegImport(@"C:\x\file.txt"));
        Assert.Throws<ArgumentException>(() => PrivilegedCommand.RegImport("relative.reg"));
        Assert.Throws<ArgumentException>(() => PrivilegedCommand.FirewallRuleRemove("x'; Remove-Item C:\\"));
        Assert.Throws<ArgumentException>(() => PrivilegedCommand.ServiceCreate("Svc", "C:\\a.exe", "Boot", "Svc"));
        Assert.Throws<ArgumentException>(() => PrivilegedCommand.FirewallRuleAdd("n", "In", "Allow", "C:\\a.exe", "TCP", "80; calc"));
        var pf = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
        Assert.Throws<ArgumentException>(() => PrivilegedCommand.RecycleProgramFolder(pf));
        Assert.Throws<ArgumentException>(() => PrivilegedCommand.RecycleProgramFolder(Path.Combine(pf, "Common Files", "X")));
        Assert.Throws<ArgumentException>(() => PrivilegedCommand.RecycleProgramFolder(Path.Combine(pf, "Windows Defender")));
        Assert.Throws<ArgumentException>(() => PrivilegedCommand.RecycleProgramFolder(@"C:\Users\x\AppData\Local\App"));

        var ok = PrivilegedCommand.RecycleProgramFolder(Path.Combine(pf, "VideoLAN", "VLC"));
        Assert.Equal("recycle-program-folder", ok.Id);
        Assert.Equal("reg-import", PrivilegedCommand.RegImport(@"C:\Data\backup.reg").Id);
        Assert.Contains("'ZoomCptService'", PrivilegedCommand.ServiceRemove("ZoomCptService").Args[^1]);
        Assert.Equal("/reg:64", PrivilegedCommand.RegImport(@"C:\Data\backup.reg").Args[^1]);
    }
}
