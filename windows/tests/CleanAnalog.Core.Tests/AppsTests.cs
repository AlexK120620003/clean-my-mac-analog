using CleanAnalog.Core.Apps;
using CleanAnalog.Core.FileSystem;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Safety;

namespace CleanAnalog.Core.Tests;

public class CommandLineTests
{
    [Theory]
    [InlineData("\"C:\\Program Files\\App\\unins000.exe\" /S", "C:\\Program Files\\App\\unins000.exe", "/S")]
    [InlineData("C:\\Program Files\\App\\uninstall.exe /quiet /norestart", "C:\\Program Files\\App\\uninstall.exe", "/quiet /norestart")]
    [InlineData("C:\\Program Files (x86)\\Foo Bar\\Uninst.exe", "C:\\Program Files (x86)\\Foo Bar\\Uninst.exe", "")]
    [InlineData("MsiExec.exe /I{12345678-1234-1234-1234-123456789ABC}", "MsiExec.exe", "/I{12345678-1234-1234-1234-123456789ABC}")]
    [InlineData("rundll32.exe C:\\x\\a.dll,Start", "rundll32.exe", "C:\\x\\a.dll,Start")]
    [InlineData("C:\\Tools\\run.bat --now", "C:\\Tools\\run.bat", "--now")]
    public void Splits(string cmd, string exe, string args)
    {
        var p = CommandLine.Split(cmd)!;
        Assert.Equal(exe, p.FileName);
        Assert.Equal(args, p.Arguments);
    }

    [Fact]
    public void IconIndexIsStripped()
    {
        Assert.Equal(("C:\\App\\app.exe", 0), CommandLine.SplitIcon("\"C:\\App\\app.exe\",0"));
        Assert.Equal(("C:\\App\\app.ico", 0), CommandLine.SplitIcon("C:\\App\\app.ico"));
        Assert.Equal(("C:\\App\\app.exe", -101), CommandLine.SplitIcon("C:\\App\\app.exe,-101"));
    }
}

public class UninstallEntryTests
{
    static Dictionary<string, object?> V(params (string, object?)[] kv) => kv.ToDictionary(k => k.Item1, k => k.Item2, StringComparer.OrdinalIgnoreCase);

    [Fact]
    public void ParsesAnInstallerEntry()
    {
        var app = UninstallEntryParser.Parse("Obsidian", V(
            ("DisplayName", "Obsidian"), ("DisplayVersion", "1.9.12"), ("Publisher", "Obsidian"),
            ("InstallLocation", "\"C:\\Program Files\\Obsidian\\\""), ("InstallDate", "20250114"), ("EstimatedSize", 512000),
            ("UninstallString", "\"C:\\Program Files\\Obsidian\\Uninstall Obsidian.exe\" /allusers"),
            ("DisplayIcon", "C:\\Program Files\\Obsidian\\Obsidian.exe,0")), RegHive.LocalMachine, RegView.Registry64)!;
        Assert.Equal("HKLM64\\Obsidian", app.Id);
        Assert.Equal(AppSource.Installer, app.Source);
        Assert.Equal("C:\\Program Files\\Obsidian", app.InstallLocation);
        Assert.Equal(new DateTime(2025, 1, 14), app.InstallDate!.Value.Date);
        Assert.Equal(512000L * 1024, app.EstimatedBytes);
        Assert.Equal("C:\\Program Files\\Obsidian\\Obsidian.exe", app.MainExecutable);
        Assert.False(app.IsProtected);
        Assert.Equal(@"HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Obsidian", app.RegistryKey);
    }

    [Fact]
    public void HidesWhatSettingsHides()
    {
        Assert.Null(UninstallEntryParser.Parse("x", V(("DisplayName", "")), RegHive.LocalMachine, RegView.Registry64));
        Assert.Null(UninstallEntryParser.Parse("x", V(("DisplayName", "Part"), ("SystemComponent", 1)), RegHive.LocalMachine, RegView.Registry64));
        Assert.Null(UninstallEntryParser.Parse("x", V(("DisplayName", "Fix"), ("ParentKeyName", "Office")), RegHive.LocalMachine, RegView.Registry64));
        Assert.Null(UninstallEntryParser.Parse("x", V(("DisplayName", "Fix"), ("ReleaseType", "Security Update")), RegHive.LocalMachine, RegView.Registry64));
        Assert.Null(UninstallEntryParser.Parse("KB5000001", V(("DisplayName", "Update")), RegHive.LocalMachine, RegView.Registry64));
    }

    [Fact]
    public void MsiEntriesUninstallWithMsiexecSlashX()
    {
        using var m = new TempMachine();
        var guid = "{12345678-1234-1234-1234-123456789ABC}";
        var app = UninstallEntryParser.Parse(guid, V(("DisplayName", "Tool"), ("WindowsInstaller", 1), ("UninstallString", "MsiExec.exe /I" + guid)),
            RegHive.LocalMachine, RegView.Registry32)!;
        Assert.Equal(AppSource.Msi, app.Source);
        Assert.Equal(guid, app.ProductCode);
        Assert.Equal("HKLM32\\" + guid, app.Id);
        var cmd = UninstallCommandBuilder.For(app, m.Env)!;
        Assert.Equal(Path.Combine(m.Env.Windows, "System32", "msiexec.exe"), cmd.FileName);
        Assert.Equal("/x " + guid, cmd.Arguments);
    }

    [Fact]
    public void UsesTheProgramsOwnUninstaller()
    {
        using var m = new TempMachine();
        var app = UninstallEntryParser.Parse("App", V(("DisplayName", "App"), ("UninstallString", "C:\\Program Files\\App\\unins000.exe"),
            ("QuietUninstallString", "\"C:\\Program Files\\App\\unins000.exe\" /SILENT")), RegHive.CurrentUser, RegView.Default)!;
        Assert.True(app.PerUser);
        var cmd = UninstallCommandBuilder.For(app, m.Env)!;
        Assert.Equal("C:\\Program Files\\App\\unins000.exe", cmd.FileName);
        Assert.Equal("", cmd.Arguments);
        // A relative program name is never run.
        var odd = app with { UninstallString = "unins000.exe", QuietUninstallString = null };
        Assert.Null(UninstallCommandBuilder.For(odd, m.Env));
    }

    [Fact]
    public void WindowsComponentsAreProtectedAndRuntimesWarned()
    {
        var edge = UninstallEntryParser.Parse("Microsoft Edge", V(("DisplayName", "Microsoft Edge"), ("Publisher", "Microsoft Corporation"),
            ("UninstallString", "C:\\x\\setup.exe --uninstall")), RegHive.LocalMachine, RegView.Registry32)!;
        Assert.True(edge.IsProtected);
        Assert.Equal(AppSource.System, edge.Source);
        var vc = UninstallEntryParser.Parse("{A}", V(("DisplayName", "Microsoft Visual C++ 2015-2022 Redistributable (x64)"), ("Publisher", "Microsoft Corporation"),
            ("UninstallString", "\"C:\\ProgramData\\Package Cache\\{A}\\VC_redist.x64.exe\" /uninstall")), RegHive.LocalMachine, RegView.Registry32)!;
        Assert.False(vc.IsProtected);
        Assert.NotNull(vc.Warning);
        var none = UninstallEntryParser.Parse("y", V(("DisplayName", "Orphan")), RegHive.LocalMachine, RegView.Registry64)!;
        Assert.True(none.IsProtected);
        var noRemove = UninstallEntryParser.Parse("z", V(("DisplayName", "Locked"), ("NoRemove", 1), ("UninstallString", "C:\\a.exe")), RegHive.LocalMachine, RegView.Registry64)!;
        Assert.True(noRemove.IsProtected);
    }

    [Fact]
    public void InventoryReadsAllViewsAndStorePackages()
    {
        var reg = new MemoryRegistry();
        reg.Key(RegHive.LocalMachine, UninstallEntryParser.UninstallPath + "\\A", RegView.Registry64, V(("DisplayName", "Alpha"), ("UninstallString", "C:\\a\\u.exe")));
        reg.Key(RegHive.LocalMachine, UninstallEntryParser.UninstallPath + "\\B", RegView.Registry32, V(("DisplayName", "Beta"), ("UninstallString", "C:\\b\\u.exe")));
        reg.Key(RegHive.CurrentUser, @"Software\Microsoft\Windows\CurrentVersion\Uninstall\C", values: V(("DisplayName", "Gamma"), ("UninstallString", "C:\\c\\u.exe")));
        var store = new FakeStore([
            new StorePackage("Spotify", "SpotifyAB.SpotifyMusic_zpdnekdrzrea0", "full", "Spotify", "Spotify AB", "1.2", null, null, false, false, false, false),
            new StorePackage("VCLibs", "Microsoft.VCLibs_8wekyb3d8bbwe", "full2", "VCLibs", "Microsoft", "14", null, null, true, false, false, false),
            new StorePackage("Calc", "Microsoft.WindowsCalculator_8wekyb3d8bbwe", "full3", "Calculator", "Microsoft", "11", null, null, false, false, true, false),
        ]);
        var r = new AppInventory(reg, store).Read();
        Assert.Equal(["Alpha", "Beta", "Calculator", "Gamma", "Spotify"], r.Apps.Select(a => a.Name).Order().ToArray());
        var spotify = r.Apps.Single(a => a.Name == "Spotify");
        Assert.Equal(AppSource.Store, spotify.Source);
        Assert.True(spotify.IsProtected); // Store apps are listed read-only.
        Assert.Equal(AppSource.System, r.Apps.Single(a => a.Name == "Calculator").Source);
    }

    [Fact]
    public void StoreFailureIsReportedNotFatal()
    {
        var r = new AppInventory(new MemoryRegistry(), new FakeStore(null)).Read();
        Assert.Null(r.Packages);
        Assert.NotNull(r.StoreProblem);
    }

    sealed class FakeStore(IReadOnlyList<StorePackage>? list) : IStorePackages
    {
        public IReadOnlyList<StorePackage> List() => list ?? throw new InvalidOperationException("Package manager unavailable");
    }
}

public class UserAssistTests
{
    [Fact]
    public void Rot13RoundTrips() => Assert.Equal("Hello, World 123", UserAssist.Rot13(UserAssist.Rot13("Hello, World 123")));

    [Fact]
    public void DecodesKnownFolderPathsAndLastRun()
    {
        using var m = new TempMachine();
        var when = new DateTimeOffset(2026, 3, 1, 12, 0, 0, TimeSpan.Zero);
        var name = UserAssist.Rot13("{6D809377-6AF0-444B-8957-A3773F02200E}\\Obsidian\\Obsidian.exe");
        var rec = UserAssist.ParseValue(name, UserAssist.EncodeValue(7, when), m.Env)!;
        Assert.Equal(Path.Combine(m.Env.ProgramFiles, "Obsidian", "Obsidian.exe"), rec.Path);
        Assert.Equal(7, rec.RunCount);
        Assert.Equal(when, rec.LastRun);
    }

    [Fact]
    public void LastUsedMatchesInstallFolderAndPackages()
    {
        using var m = new TempMachine();
        var early = DateTimeOffset.Now.AddDays(-40);
        var late = DateTimeOffset.Now.AddDays(-2);
        var idx = new LastUsedIndex([
            new LaunchRecord(Path.Combine(m.Env.ProgramFiles, "Obsidian", "Obsidian.exe"), 3, early),
            new LaunchRecord(Path.Combine(m.Env.ProgramFiles, "Obsidian", "Helper.exe"), 1, late),
            new LaunchRecord(Path.Combine(m.Env.ProgramFiles, "Obsidian", "unins000.exe"), 1, DateTimeOffset.Now),
            new LaunchRecord("SpotifyAB.SpotifyMusic_zpdnekdrzrea0!Spotify", 9, early),
        ]);
        var app = new InstalledApp { Id = "a", Name = "Obsidian", InstallLocation = Path.Combine(m.Env.ProgramFiles, "Obsidian") };
        Assert.Equal(late, idx.For(app));
        var store = new InstalledApp { Id = "s", Name = "Spotify", Source = AppSource.Store, PackageFamilyName = "SpotifyAB.SpotifyMusic_zpdnekdrzrea0" };
        Assert.Equal(early, idx.For(store));
        Assert.Null(idx.For(new InstalledApp { Id = "b", Name = "Other", InstallLocation = m.Env.ProgramFiles }));
    }

    [Fact]
    public void ReadsFromTheRegistry()
    {
        using var m = new TempMachine();
        var reg = new MemoryRegistry();
        reg.Key(RegHive.CurrentUser, UserAssist.KeyPath + @"\{CEBFF5CD-ACE2-4F4F-9178-9926F41749EA}\Count", values: new Dictionary<string, object?>
        {
            [UserAssist.Rot13(@"C:\Tools\a.exe")] = UserAssist.EncodeValue(2, DateTimeOffset.Now),
            [UserAssist.Rot13("UEME_CTLSESSION")] = new byte[16],
        });
        var recs = UserAssist.Read(reg, m.Env);
        Assert.Single(recs);
        Assert.Equal(@"C:\Tools\a.exe", recs[0].Path);
    }
}

public class AppNamesTests
{
    [Theory]
    [InlineData("Oracle VirtualBox 7.2.2", "Oracle VirtualBox")]
    [InlineData("PuTTY release 0.83 (64-bit)", "PuTTY release")]
    [InlineData("Microsoft .NET Runtime - 8.0.14 (x64)", "Microsoft .NET Runtime")]
    [InlineData("Visual Studio Community 2026", "Visual Studio Community")]
    [InlineData("Obsidian", "Obsidian")]
    public void CoreNames(string input, string expected) => Assert.Equal(expected, AppNames.CoreName(input));

    [Theory]
    [InlineData("JetBrains s.r.o.", "JetBrains")]
    [InlineData("Spotify AB", "Spotify")]
    [InlineData("Google LLC", "Google")]
    [InlineData("Zoom Video Communications, Inc.", "Zoom Video Communications")]
    public void Publishers(string input, string expected) => Assert.Equal(expected, AppNames.CleanPublisher(input));

    [Fact]
    public void GuessesNamesFromIds()
    {
        Assert.Equal("Spotify Music", AppNames.GuessName("SpotifyAB.SpotifyMusic_zpdnekdrzrea0"));
        Assert.Equal("Zoom", AppNames.GuessName("zoom"));
        Assert.True(AppNames.LooksLikePackageFamily("SpotifyAB.SpotifyMusic_zpdnekdrzrea0"));
        Assert.False(AppNames.LooksLikePackageFamily("Spotify"));
    }

    [Fact]
    public void MatchStrengths()
    {
        var code = new AppKeys(new InstalledApp { Id = "c", Name = "Microsoft Visual Studio Code (User)", Publisher = "Microsoft Corporation",
            InstallLocation = @"C:\Users\x\AppData\Local\Programs\Microsoft VS Code", DisplayIcon = @"C:\Users\x\AppData\Local\Programs\Microsoft VS Code\Code.exe" });
        Assert.Equal(NameMatch.Exact, code.Match("Code"));
        Assert.Equal(NameMatch.Exact, code.Match("Visual Studio Code"));
        Assert.Equal(NameMatch.None, code.Match("Microsoft")); // generic word, never a match on its own
        var jb = new AppKeys(new InstalledApp { Id = "p", Name = "PyCharm Community Edition 2024.1", Publisher = "JetBrains s.r.o." });
        Assert.Equal(NameMatch.Vendor, jb.Match("JetBrains"));
        Assert.Equal(NameMatch.Token, jb.Match("pycharm"));
        Assert.Equal(NameMatch.None, jb.Match("Data"));
        Assert.True(AppNames.IsShared("Microsoft"));
        Assert.True(AppNames.IsShared("Packages"));
        Assert.True(AppNames.IsShared("{1234}"));
        Assert.False(AppNames.IsShared("Spotify"));
    }
}

public class LeftoverTests
{
    static AppKeys App(string name, string? publisher = null) =>
        new(new InstalledApp { Id = name + publisher, Name = name, Publisher = publisher });

    [Fact]
    public void FindsHighAndLowConfidenceData()
    {
        using var m = new TempMachine();
        var e = m.Env;
        m.File(Path.Combine(e.RoamingAppData, "Obsidian", "obsidian.json"));
        m.File(Path.Combine(e.LocalAppData, "Obsidian Labs", "x.log"));         // publisher folder
        m.File(Path.Combine(e.RoamingAppData, "Notion", "state.json"));          // another app
        m.File(Path.Combine(e.RoamingAppData, "Microsoft", "Obsidian", "x"));    // under a shared folder: never
        m.File(Path.Combine(FolderIndex.StartMenu(e), "Obsidian.lnk"), 100);
        var obsidian = App("Obsidian", "Obsidian Labs Inc.");
        var notion = App("Notion", "Notion Labs, Inc.");
        var finder = new AppLeftoverFinder(e, new DirectorySizer(new RoundedAllocatedSize()), FolderIndex.Build(e), [obsidian, notion]);
        var items = finder.Find(obsidian, afterUninstall: false);
        var data = items.Single(i => i.Path == Path.Combine(e.RoamingAppData, "Obsidian"));
        Assert.Equal("high", data.Tag);
        Assert.True(data.SelectedByDefault);
        Assert.True(data.SizeBytes > 0);
        var lnk = items.Single(i => i.Path.EndsWith("Obsidian.lnk"));
        Assert.Equal("high", lnk.Tag);
        var vendor = items.Single(i => i.Path == Path.Combine(e.LocalAppData, "Obsidian Labs"));
        Assert.Equal("low", vendor.Tag);
        Assert.False(vendor.SelectedByDefault);
        Assert.DoesNotContain(items, i => i.Path.Contains("Notion"));
        Assert.DoesNotContain(items, i => i.Path.Contains(Path.Combine("Microsoft", "Obsidian")));
    }

    [Fact]
    public void ContestedNamesAreDroppedOrLow()
    {
        using var m = new TempMachine();
        m.File(Path.Combine(m.Env.RoamingAppData, "Zoom", "a"));
        var a = App("Zoom");
        var b = App("Zoom Rooms");     // "Zoom" is one word of its name
        var c = App("Zoom", "Other");  // exact twin
        var finder = new AppLeftoverFinder(m.Env, new DirectorySizer(new RoundedAllocatedSize()), FolderIndex.Build(m.Env), [a, b]);
        Assert.Equal("low", finder.Find(a, false).Single().Tag);
        var twin = new AppLeftoverFinder(m.Env, new DirectorySizer(new RoundedAllocatedSize()), FolderIndex.Build(m.Env), [a, c]);
        Assert.Empty(twin.Find(a, false));
    }

    [Fact]
    public void InstallFolderAfterUninstallNeedsAdminInProgramFiles()
    {
        using var m = new TempMachine();
        var loc = Path.Combine(m.Env.ProgramFiles, "Tooly");
        m.File(Path.Combine(loc, "left.dat"));
        var app = new AppKeys(new InstalledApp { Id = "t", Name = "Tooly", InstallLocation = loc });
        var finder = new AppLeftoverFinder(m.Env, new DirectorySizer(new RoundedAllocatedSize()), FolderIndex.Build(m.Env), [app]);
        Assert.Empty(finder.Find(app, afterUninstall: false));
        var item = finder.Find(app, afterUninstall: true).Single();
        Assert.True(item.RequiresAdmin);
        Assert.False(item.SelectedByDefault);
    }

    [Fact]
    public void ScopeAllowsReviewedFoldersOnly()
    {
        using var m = new TempMachine();
        var env = m.Env;
        var policy = new SafetyPolicy(env);
        ScanItem Dir(string p) => new() { Path = p, ModuleId = "leftovers", IsDirectory = true };
        var spotify = Dir(Path.Combine(env.RoamingAppData, "Spotify"));
        var lnk = new ScanItem { Path = Path.Combine(FolderIndex.StartMenu(env), "Spotify.lnk"), ModuleId = "leftovers" };
        var ms = Dir(Path.Combine(env.RoamingAppData, "Microsoft"));
        var deep = Dir(Path.Combine(env.RoamingAppData, "A", "B", "C"));
        var scope = LeftoverScope.For([spotify, lnk, ms, deep], env);
        Assert.True(policy.Check(spotify.Path, scope).Allowed);
        Assert.True(policy.Check(lnk.Path, scope).Allowed);
        Assert.False(policy.Check(ms.Path, scope).Allowed);
        Assert.False(policy.Check(deep.Path, scope).Allowed);
        Assert.False(policy.Check(env.RoamingAppData, scope).Allowed);
        Assert.False(policy.Check(Path.Combine(env.RoamingAppData, "Microsoft", "Protect", "x"), scope).Allowed);
        // User exclusions still win.
        var excluded = new SafetyPolicy(env, [spotify.Path]);
        Assert.False(excluded.Check(spotify.Path, scope).Allowed);
    }
}

public class OrphanScannerTests
{
    sealed class Links(Dictionary<string, string> map) : IShortcutResolver
    {
        public ShortcutInfo? Resolve(string lnkPath) => map.TryGetValue(Path.GetFileName(lnkPath), out var t) ? new ShortcutInfo(t, null) : null;
    }

    static void Age(string dir, int days)
    {
        foreach (var f in Directory.EnumerateFiles(dir, "*", SearchOption.AllDirectories)) File.SetLastWriteTime(f, DateTime.Now.AddDays(-days));
        Directory.SetLastWriteTime(dir, DateTime.Now.AddDays(-days));
    }

    [Fact]
    public void FindsOrphansWithEvidence()
    {
        using var m = new TempMachine();
        var e = m.Env;
        m.File(Path.Combine(e.RoamingAppData, "Obsidian", "a"));
        m.File(Path.Combine(e.RoamingAppData, "Zoom", "data.bin"));
        m.File(Path.Combine(e.LocalAppData, "Zoom", "logs.txt"));
        m.File(Path.Combine(e.RoamingAppData, "FooTool", "x"));
        m.File(Path.Combine(e.RoamingAppData, "Fresh", "x"));                 // still used: skipped
        m.File(Path.Combine(e.LocalAppData, "Packages", "OldVendor.OldApp_abcdefghijk12", "Settings", "s.dat"));
        m.File(Path.Combine(e.LocalAppData, "Packages", "Live.App_abcdefghijk34", "s.dat"));
        m.File(Path.Combine(e.LocalAppData, "Programs", "gone-app", "resources", "app.asar"));
        m.File(Path.Combine(FolderIndex.StartMenu(e), "Gone Player.lnk"), 100);
        m.File(Path.Combine(e.RoamingAppData, "MyGame", "SaveGames", "slot1.sav"));
        m.File(Path.Combine(e.LocalAppData, "MyGame", "cache.bin"));
        foreach (var d in Directory.GetDirectories(e.RoamingAppData).Concat(Directory.GetDirectories(e.LocalAppData))
                     .Concat(Directory.GetDirectories(Path.Combine(e.LocalAppData, "Packages"))).Concat(Directory.GetDirectories(Path.Combine(e.LocalAppData, "Programs"))))
            if (!d.EndsWith("Fresh")) Age(d, 150);
        File.SetLastWriteTime(Path.Combine(FolderIndex.StartMenu(e), "Gone Player.lnk"), DateTime.Now.AddDays(-150));

        var scanner = new OrphanScanner(e, new DirectorySizer(new RoundedAllocatedSize()),
            new Links(new() { ["Gone Player.lnk"] = Path.Combine(e.ProgramFiles, "Gone Player", "player.exe") }));
        var apps = new[] { new AppKeys(new InstalledApp { Id = "o", Name = "Obsidian" }) };
        var r = scanner.Scan(apps, new HashSet<string> { "Live.App_abcdefghijk34" }, new HashSet<string>());
        var g = r.Groups;

        Assert.DoesNotContain(r.Result.Items, i => i.Path.Contains("Obsidian"));
        Assert.DoesNotContain(r.Result.Items, i => i.Path.Contains("Fresh"));
        Assert.DoesNotContain(r.Result.Items, i => i.Path.Contains("Live.App"));
        Assert.True(g["zoom"].High);
        Assert.Equal("Probably Zoom", g["zoom"].Name);
        Assert.Equal(2, r.Result.Items.Count(i => i.CategoryId == "zoom"));
        Assert.False(g["footool"].High);
        Assert.True(g[AppNames.Norm("Old App")].High);
        Assert.True(g["goneapp"].High);
        Assert.True(g["goneplayer"].High);
        Assert.False(g["mygame"].High); // saved games are never High
        Assert.All(r.Result.Items, i => Assert.False(i.SelectedByDefault));
    }

    [Fact]
    public void UnknownStoreListSkipsPackageFolders()
    {
        using var m = new TempMachine();
        var pkg = Path.Combine(m.Env.LocalAppData, "Packages", "OldVendor.OldApp_abcdefghijk12");
        m.File(Path.Combine(pkg, "s.dat"));
        Age(pkg, 120);
        var scanner = new OrphanScanner(m.Env, new DirectorySizer(new RoundedAllocatedSize()), new Links([]));
        var r = scanner.Scan([], packageFamilies: null, new HashSet<string>());
        Assert.Empty(r.Result.Items);
    }

    [Fact]
    public void RunningProgramsAndInstalledFoldersAreNotOrphans()
    {
        using var m = new TempMachine();
        m.File(Path.Combine(m.Env.RoamingAppData, "PortableThing", "x"));
        m.File(Path.Combine(m.Env.LocalAppData, "Programs", "Kept", "kept.exe"));
        Age(Path.Combine(m.Env.RoamingAppData, "PortableThing"), 100);
        Age(Path.Combine(m.Env.LocalAppData, "Programs", "Kept"), 100);
        var kept = new AppKeys(new InstalledApp { Id = "k", Name = "Something Else", InstallLocation = Path.Combine(m.Env.LocalAppData, "Programs", "Kept") });
        var scanner = new OrphanScanner(m.Env, new DirectorySizer(new RoundedAllocatedSize()), new Links([]));
        var r = scanner.Scan([kept], new HashSet<string>(), new HashSet<string> { "portablething.exe" });
        Assert.Empty(r.Result.Items);
    }

    [Fact]
    public void BrokenUninstallEntries()
    {
        using var m = new TempMachine();
        var real = m.File(Path.Combine(m.Env.ProgramFiles, "Here", "unins.exe"));
        var apps = new[]
        {
            new InstalledApp { Id = "1", Name = "Here", UninstallString = real, RegistryKey = "HKLM\\x\\1" },
            new InstalledApp { Id = "2", Name = "Gone", UninstallString = Path.Combine(m.Env.ProgramFiles, "Gone", "unins.exe"), RegistryKey = "HKLM\\x\\2" },
            new InstalledApp { Id = "3", Name = "Offline", UninstallString = "Q:\\Gone\\unins.exe", RegistryKey = "HKLM\\x\\3" },
        };
        var broken = OrphanScanner.BrokenEntries(apps, p => File.Exists(p) || Directory.Exists(p));
        Assert.Equal("Gone", Assert.Single(broken).Name);
    }
}
