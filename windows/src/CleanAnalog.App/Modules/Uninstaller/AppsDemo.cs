using System.IO;
using System.Text;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Apps;
using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Services;
using CleanAnalog.Core.Startup;
using CleanAnalog.Platform.Updates;

namespace CleanAnalog.App.Modules.Uninstaller;

/// <summary>
/// The demo machine for Uninstaller, Updates, Leftovers and Startup Items. Every fake works on
/// the in-memory registry or on files under the demo root; nothing reaches the real system.
/// </summary>
public static class AppsDemo
{
    public sealed record DemoApp(string Key, RegHive Hive, RegView View, string Name, string Publisher, string Version,
        string? Folder, long SizeKb, int InstalledDaysAgo, string? Exe, bool Msi = false, bool System = false);

    /// <summary>Installed programs. Their folders and data are written by <see cref="AppsDemoSeed"/>.</summary>
    public static IReadOnlyList<DemoApp> Apps(PathEnvironment env) =>
    [
        new("Obsidian", RegHive.LocalMachine, RegView.Registry64, "Obsidian", "Obsidian", "1.9.12", Path.Combine(env.ProgramFiles, "Obsidian"), 412_000, 210, "Obsidian.exe"),
        new("slack", RegHive.CurrentUser, RegView.Default, "Slack", "Slack Technologies Inc.", "4.46.101", Path.Combine(env.LocalAppData, "slack"), 380_000, 400, "slack.exe"),
        new("Discord", RegHive.CurrentUser, RegView.Default, "Discord", "Discord Inc.", "1.0.9205", Path.Combine(env.LocalAppData, "Discord"), 420_000, 300, "Discord.exe"),
        new("{771FD6B0-FA20-440A-A002-3B3BAC16DC50}_is1", RegHive.CurrentUser, RegView.Default, "Microsoft Visual Studio Code (User)", "Microsoft Corporation", "1.104.2",
            Path.Combine(env.LocalAppData, "Programs", "Microsoft VS Code"), 610_000, 520, "Code.exe"),
        new("Figma", RegHive.CurrentUser, RegView.Default, "Figma", "Figma, Inc.", "125.8.6", Path.Combine(env.LocalAppData, "Figma"), 290_000, 90, "Figma.exe"),
        new("7-Zip", RegHive.LocalMachine, RegView.Registry64, "7-Zip 24.08 (x64)", "Igor Pavlov", "24.08", Path.Combine(env.ProgramFiles, "7-Zip"), 5_900, 700, "7zFM.exe"),
        new("VLC media player", RegHive.LocalMachine, RegView.Registry64, "VLC media player", "VideoLAN", "3.0.21", Path.Combine(env.ProgramFiles, "VideoLAN", "VLC"), 168_000, 640, "vlc.exe"),
        new("{8D4A7E31-6C2B-4F0E-9A51-2B7C3D4E5F60}", RegHive.LocalMachine, RegView.Registry32, "Zoom Workplace", "Zoom Video Communications, Inc.", "6.4.1",
            Path.Combine(env.ProgramFilesX86, "Zoom"), 250_000, 150, "Zoom.exe", Msi: true),
        new("Git_is1", RegHive.LocalMachine, RegView.Registry64, "Git", "The Git Development Community", "2.48.1", Path.Combine(env.ProgramFiles, "Git"), 340_000, 365, "git-bash.exe"),
        new("Steam", RegHive.LocalMachine, RegView.Registry32, "Steam", "Valve Corporation", "2.10.91.91", Path.Combine(env.ProgramFilesX86, "Steam"), 0, 900, "steam.exe"),
        new("{A1B2C3D4-0000-4000-8000-000000000140}", RegHive.LocalMachine, RegView.Registry32, "Microsoft Visual C++ 2015-2022 Redistributable (x64) - 14.40.33810",
            "Microsoft Corporation", "14.40.33810.0", null, 20_000, 400, null, System: true),
        new("Microsoft Edge", RegHive.LocalMachine, RegView.Registry32, "Microsoft Edge", "Microsoft Corporation", "131.0.2903.70",
            Path.Combine(env.ProgramFilesX86, "Microsoft", "Edge", "Application"), 0, 800, "msedge.exe", System: true),
    ];

    /// <summary>The demo registry: uninstall entries (one of them broken), Run keys, StartupApproved and UserAssist.</summary>
    public static MemoryRegistry BuildRegistry(PathEnvironment env)
    {
        var reg = new MemoryRegistry();
        var now = DateTimeOffset.Now;
        foreach (var a in Apps(env))
        {
            var path = a.Hive == RegHive.CurrentUser ? @"Software\Microsoft\Windows\CurrentVersion\Uninstall\" + a.Key : UninstallEntryParser.UninstallPath + "\\" + a.Key;
            var exe = a.Folder != null && a.Exe != null ? Path.Combine(a.Folder, a.Exe) : null;
            var values = new Dictionary<string, object?>(StringComparer.OrdinalIgnoreCase)
            {
                ["DisplayName"] = a.Name,
                ["DisplayVersion"] = a.Version,
                ["Publisher"] = a.Publisher,
                ["InstallDate"] = now.AddDays(-a.InstalledDaysAgo).ToString("yyyyMMdd"),
            };
            if (a.SizeKb > 0) values["EstimatedSize"] = (int)a.SizeKb;
            if (a.Folder != null) values["InstallLocation"] = a.Folder + "\\";
            if (exe != null) values["DisplayIcon"] = exe + ",0";
            if (a.Msi)
            {
                values["WindowsInstaller"] = 1;
                values["UninstallString"] = "MsiExec.exe /X" + a.Key;
            }
            else if (a.Name.StartsWith("Microsoft Visual C++"))
                values["UninstallString"] = $"\"{Path.Combine(env.ProgramData, "Package Cache", a.Key, "VC_redist.x64.exe")}\" /uninstall";
            else if (a.Name == "Microsoft Edge")
                values["UninstallString"] = $"\"{Path.Combine(a.Folder!, "131.0.2903.70", "Installer", "setup.exe")}\" --uninstall --msedge --system-level";
            else if (a.Folder != null)
                values["UninstallString"] = $"\"{Path.Combine(a.Folder, a.Name == "Steam" ? "uninstall.exe" : "unins000.exe")}\"";
            reg.Key(a.Hive, path, a.View, values);
        }
        // Listed as installed, but the uninstaller is gone.
        reg.Key(RegHive.LocalMachine, UninstallEntryParser.UninstallPath + @"\PaintShop Trial", RegView.Registry32, new Dictionary<string, object?>
        {
            ["DisplayName"] = "PaintShop Trial",
            ["Publisher"] = "Corel Corporation",
            ["DisplayVersion"] = "2023",
            ["UninstallString"] = $"\"{Path.Combine(env.ProgramFilesX86, "Corel", "PaintShop Trial", "uninstall.exe")}\"",
        });

        AddTraces(reg, env);

        // Startup entries.
        reg.Key(RegHive.CurrentUser, StartupScanner.RunPath, values: new Dictionary<string, object?>
        {
            ["Discord"] = $"\"{Path.Combine(env.LocalAppData, "Discord", "Update.exe")}\" --processStart Discord.exe",
            ["com.squirrel.slack.slack"] = $"\"{Path.Combine(env.LocalAppData, "slack", "slack.exe")}\" --process-start-args --startup",
            ["Spotify"] = $"\"{Path.Combine(env.RoamingAppData, "Spotify", "Spotify.exe")}\" --autostart --minimized",
            ["OldTrayHelper"] = $"\"{Path.Combine(env.LocalAppData, "OldTrayHelper", "trayhelper.exe")}\" /background",
            ["Steam"] = $"\"{Path.Combine(env.ProgramFilesX86, "Steam", "steam.exe")}\" -silent",
        });
        reg.SetBinary(RegHive.CurrentUser, StartupApproved.Run, "Discord", StartupApproved.Encode(true));
        reg.SetBinary(RegHive.CurrentUser, StartupApproved.Run, "Steam", StartupApproved.Encode(false, now.AddDays(-45)));
        reg.Key(RegHive.LocalMachine, StartupScanner.RunPath, RegView.Registry64, new Dictionary<string, object?>
        {
            ["SecurityHealth"] = Path.Combine(env.Windows, "System32", "SecurityHealthSystray.exe"),
            ["RtkAudUService"] = $"\"{Path.Combine(env.ProgramFiles, "Realtek", "Audio", "RtkAudUService64.exe")}\" -background",
        });
        reg.Key(RegHive.LocalMachine, StartupScanner.RunPath, RegView.Registry32, new Dictionary<string, object?>
        {
            ["ZoomUpdater"] = $"\"{Path.Combine(env.ProgramFilesX86, "Zoom", "ZoomUpdater.exe")}\" /check",
        });
        reg.Key(RegHive.CurrentUser, StartupScanner.RunOncePath, values: new Dictionary<string, object?>
        {
            ["FinishVlcSetup"] = $"\"{Path.Combine(env.ProgramFiles, "VideoLAN", "VLC", "vlc.exe")}\" --reset-config",
        });

        // Last used (UserAssist).
        var ua = UserAssist.KeyPath + @"\{CEBFF5CD-ACE2-4F4F-9178-9926F41749EA}\Count";
        var launches = new Dictionary<string, object?>();
        void Ran(string exe, int count, int daysAgo) => launches[UserAssist.Rot13(exe)] = UserAssist.EncodeValue(count, now.AddDays(-daysAgo).AddHours(-3));
        Ran(Path.Combine(env.ProgramFiles, "Obsidian", "Obsidian.exe"), 140, 0);
        Ran(Path.Combine(env.LocalAppData, "slack", "slack.exe"), 300, 1);
        Ran(Path.Combine(env.LocalAppData, "Discord", "Discord.exe"), 80, 6);
        Ran(Path.Combine(env.LocalAppData, "Programs", "Microsoft VS Code", "Code.exe"), 500, 0);
        Ran(Path.Combine(env.LocalAppData, "Figma", "Figma.exe"), 12, 75);
        Ran(Path.Combine(env.ProgramFiles, "7-Zip", "7zFM.exe"), 9, 33);
        Ran(Path.Combine(env.ProgramFiles, "VideoLAN", "VLC", "vlc.exe"), 40, 210);
        Ran(Path.Combine(env.ProgramFilesX86, "Zoom", "Zoom.exe"), 15, 120);
        Ran(Path.Combine(env.ProgramFilesX86, "Steam", "steam.exe"), 60, 400);
        launches[UserAssist.Rot13("SpotifyAB.SpotifyMusic_zpdnekdrzrea0!Spotify")] = UserAssist.EncodeValue(90, now.AddDays(-2));
        reg.Key(RegHive.CurrentUser, ua, values: launches);
        return reg;
    }

    public sealed class DemoStore : IStorePackages
    {
        public IReadOnlyList<StorePackage> List() =>
        [
            new("SpotifyAB.SpotifyMusic", "SpotifyAB.SpotifyMusic_zpdnekdrzrea0", "SpotifyAB.SpotifyMusic_1.250.0.0_x64__zpdnekdrzrea0", "Spotify", "Spotify AB", "1.250.0.0",
                null, DateTimeOffset.Now.AddDays(-200), false, false, false, false),
            new("5319275A.WhatsAppDesktop", "5319275A.WhatsAppDesktop_cv1g1gvanyjgm", "5319275A.WhatsAppDesktop_2.2450.6.0_x64__cv1g1gvanyjgm", "WhatsApp", "WhatsApp Inc.", "2.2450.6.0",
                null, DateTimeOffset.Now.AddDays(-60), false, false, false, false),
            new("Microsoft.WindowsCalculator", "Microsoft.WindowsCalculator_8wekyb3d8bbwe", "Microsoft.WindowsCalculator_11.2409.0.0_x64__8wekyb3d8bbwe", "Windows Calculator", "Microsoft Corporation", "11.2409.0.0",
                null, DateTimeOffset.Now.AddDays(-300), false, false, true, false),
            new("Microsoft.VCLibs.140.00", "Microsoft.VCLibs.140.00_8wekyb3d8bbwe", "Microsoft.VCLibs.140.00_14.0.33519.0_x64__8wekyb3d8bbwe", "Microsoft Visual C++ Runtime", "Microsoft Corporation", "14.0.33519.0",
                null, null, true, false, false, false),
        ];
    }

    /// <summary>Demo shortcuts are small text files: "target|arguments".</summary>
    public sealed class DemoShortcuts : IShortcutResolver
    {
        public ShortcutInfo? Resolve(string lnkPath)
        {
            try
            {
                var text = File.ReadAllText(lnkPath, Encoding.UTF8);
                if (!text.StartsWith("LNK:")) return null;
                var parts = text[4..].Split('|');
                return new ShortcutInfo(parts[0], parts.Length > 1 ? parts[1] : null);
            }
            catch { return null; }
        }

        public static string Content(string target, string? args = null) => "LNK:" + target + (args != null ? "|" + args : "");
    }

    /// <summary>"Runs" an uninstaller: drops the registry entry and the install folder, only inside the demo root.</summary>
    public sealed class DemoUninstaller(MemoryRegistry reg, PathEnvironment env) : IUninstallLauncher
    {
        public async Task<(int? ExitCode, string? Error)> RunAsync(CommandParts command, CancellationToken ct = default)
        {
            await Task.Delay(900, ct);
            var inv = new AppInventory(reg, null).Read(ct);
            foreach (var app in inv.Apps)
            {
                var cmd = UninstallCommandBuilder.For(app, env);
                if (cmd == null || cmd.FileName != command.FileName || cmd.Arguments != command.Arguments || app.Hive == null || app.KeyName == null) continue;
                var path = (app.Hive == RegHive.CurrentUser ? @"Software\Microsoft\Windows\CurrentVersion\Uninstall\" : UninstallEntryParser.UninstallPath + "\\") + app.KeyName;
                reg.DeleteKey(app.Hive.Value, path, app.View ?? RegView.Default);
                if (app.InstallLocation is { } folder && Inside(folder, env.SystemDrive) && Directory.Exists(folder))
                {
                    // A real uninstaller leaves something behind now and then; so does this one.
                    foreach (var f in Directory.EnumerateFiles(folder, "*", SearchOption.AllDirectories).ToList())
                        if (!f.EndsWith(".log", StringComparison.OrdinalIgnoreCase)) File.Delete(f);
                    if (!Directory.EnumerateFileSystemEntries(folder, "*", SearchOption.AllDirectories).Any(File.Exists))
                        Directory.Delete(folder, true);
                }
                return (0, null);
            }
            return (1, "The demo uninstaller did not recognise this program.");
        }
    }

    static bool Inside(string path, string root) =>
        Path.GetFullPath(path).StartsWith(Path.GetFullPath(root).TrimEnd('\\') + "\\", StringComparison.OrdinalIgnoreCase);

    /// <summary>Forced removal of a Program Files folder in demo mode: the demo Recycle Bin, inside the demo root only.</summary>
    public static string? RecycleDemoFolder(string folder, PathEnvironment env)
    {
        if (!Inside(folder, env.SystemDrive)) return "Outside the demo machine.";
        if (!Directory.Exists(folder)) return "No longer exists";
        try { AppServices.Current.RecycleBin.Recycle(folder); return null; }
        catch (Exception ex) { return ex.Message; }
    }

    /// <summary>
    /// Registry traces of the demo programs: settings keys, file types, menu commands, a COM
    /// shell extension, App Paths and firewall rules, so the trace scan has something to find.
    /// </summary>
    static void AddTraces(MemoryRegistry reg, PathEnvironment env)
    {
        var vlc = Path.Combine(env.ProgramFiles, "VideoLAN", "VLC");
        var zoom = Path.Combine(env.ProgramFilesX86, "Zoom");
        var sevenZip = Path.Combine(env.ProgramFiles, "7-Zip");
        var psp = Path.Combine(env.ProgramFilesX86, "Corel", "PaintShop Trial");
        Dictionary<string, object?> V(params (string, object?)[] kv) => kv.ToDictionary(k => k.Item1, k => k.Item2, StringComparer.OrdinalIgnoreCase);
        const RegHive CU = RegHive.CurrentUser, LM = RegHive.LocalMachine;
        const RegView X64 = RegView.Registry64, X86 = RegView.Registry32;

        // VLC
        reg.Key(CU, @"Software\VideoLAN\VLC", values: V(("IsFirstRun", 0), ("Language", "auto")));
        reg.Key(LM, @"SOFTWARE\VideoLAN\VLC", X64, V(("", Path.Combine(vlc, "vlc.exe")), ("InstallDir", vlc), ("Version", "3.0.21")));
        reg.Key(LM, @"SOFTWARE\Classes\VLC.mp4", X64, V(("", "MP4 video (VLC)")));
        reg.Key(LM, @"SOFTWARE\Classes\VLC.mp4\DefaultIcon", X64, V(("", Path.Combine(vlc, "vlc.exe") + ",-1")));
        reg.Key(LM, @"SOFTWARE\Classes\VLC.mp4\shell\Open\command", X64, V(("", $"\"{Path.Combine(vlc, "vlc.exe")}\" --started-from-file \"%1\"")));
        reg.Key(LM, @"SOFTWARE\Classes\.mp4", X64, V(("", "VLC.mp4")));
        reg.Key(LM, @"SOFTWARE\Classes\.mp4\OpenWithProgids", X64, V(("VLC.mp4", "")));
        reg.Key(LM, @"SOFTWARE\Classes\Directory\shell\AddToPlaylistVLC", X64, V(("", "Add to VLC media player's Playlist")));
        reg.Key(LM, @"SOFTWARE\Classes\Directory\shell\AddToPlaylistVLC\command", X64, V(("", $"\"{Path.Combine(vlc, "vlc.exe")}\" --started-from-file --playlist-enqueue \"%1\"")));
        reg.Key(LM, @"SOFTWARE\Classes\Directory\shell\open\command", X64, V(("", Path.Combine(env.Windows, "explorer.exe") + " /idlist,%I,%L")));
        reg.Key(LM, @"SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\vlc.exe", X64, V(("", Path.Combine(vlc, "vlc.exe")), ("Path", vlc)));
        reg.Key(LM, @"SOFTWARE\Classes\CLSID\{9BE31822-FDAD-461B-AD51-BE1D1C159921}\InprocServer32", X64, V(("", Path.Combine(vlc, "axvlc.dll"))));

        // Zoom (32-bit MSI)
        reg.Key(CU, @"Software\Zoom", values: V(("LastUser", "demo")));
        reg.Key(CU, @"Software\Zoom\MSI", values: V(("Installed", 1)));
        reg.Key(LM, @"SOFTWARE\Zoom Video Communications\Zoom", X86, V(("InstallPath", zoom)));
        reg.Key(CU, @"Software\Classes\zoommtg", values: V(("", "URL:Zoom Launcher"), ("URL Protocol", "")));
        reg.Key(CU, @"Software\Classes\zoommtg\shell\open\command", values: V(("", $"\"{Path.Combine(zoom, "Zoom.exe")}\" \"--url=%1\"")));

        // 7-Zip: a shell extension on every file and folder.
        const string sevenClsid = "{23170F69-40C1-278A-1000-000100020000}";
        reg.Key(CU, @"Software\7-Zip", values: V(("Path", sevenZip)));
        reg.Key(CU, @"Software\7-Zip\FM", values: V(("ShowDots", 0)));
        reg.Key(LM, @"SOFTWARE\Classes\CLSID\" + sevenClsid, X64, V(("", "7-Zip Shell Extension")));
        reg.Key(LM, @"SOFTWARE\Classes\CLSID\" + sevenClsid + @"\InprocServer32", X64, V(("", Path.Combine(sevenZip, "7-zip.dll")), ("ThreadingModel", "Apartment")));
        reg.Key(LM, @"SOFTWARE\Classes\*\shellex\ContextMenuHandlers\7-Zip", X64, V(("", sevenClsid)));
        reg.Key(LM, @"SOFTWARE\Classes\Directory\shellex\ContextMenuHandlers\7-Zip", X64, V(("", sevenClsid)));
        reg.Key(LM, @"SOFTWARE\Classes\*\shellex\ContextMenuHandlers\Open With", X64, V(("", "{09799AFB-AD67-11d1-ABCD-00C04FC30936}")));
        reg.Key(LM, @"SOFTWARE\Classes\7-Zip.7z\shell\open\command", X64, V(("", $"\"{Path.Combine(sevenZip, "7zFM.exe")}\" \"%1\"")));
        reg.Key(LM, @"SOFTWARE\Classes\7-Zip.7z\DefaultIcon", X64, V(("", Path.Combine(sevenZip, "7z.dll") + ",0")));

        // Obsidian: a link protocol.
        reg.Key(CU, @"Software\Classes\obsidian", values: V(("", "URL:obsidian"), ("URL Protocol", "")));
        reg.Key(CU, @"Software\Classes\obsidian\shell\open\command", values: V(("", $"\"{Path.Combine(env.ProgramFiles, "Obsidian", "Obsidian.exe")}\" \"%1\"")));

        // PaintShop Trial: listed, its uninstaller gone; its settings and folder remain.
        reg.Key(LM, @"SOFTWARE\Corel\PaintShop Trial", X86, V(("InstallDir", psp), ("Trial", 1)));
        reg.Key(LM, @"SOFTWARE\Corel\Shared", X86, V(("Path", Path.Combine(env.ProgramFilesX86, "Corel", "Shared"))));
        reg.Key(CU, @"Software\Corel\PaintShop Trial\Preferences", values: V(("Theme", "Dark")));
        reg.Key(CU, @"Software\Classes\PaintShop.pspimage\shell\open\command", values: V(("", $"\"{Path.Combine(psp, "PaintShop.exe")}\" \"%1\"")));

        // Firewall rules: the firewall service keeps them as values.
        reg.Key(LM, FirewallRule.RulesPath, X64, V(
            ("{6A3F2C11-0D2B-4E3A-9C1B-ZOOMTCP00001}", $"v2.33|Action=Allow|Active=TRUE|Dir=In|Protocol=6|Profile=Private|App={Path.Combine(zoom, "Zoom.exe")}|Name=Zoom Video Conference|"),
            ("{6A3F2C11-0D2B-4E3A-9C1B-ZOOMUDP00001}", $"v2.33|Action=Allow|Active=TRUE|Dir=In|Protocol=17|Profile=Private|App={Path.Combine(zoom, "Zoom.exe")}|Name=Zoom Video Conference|"),
            ("{B1C2D3E4-STEAM-0000-0000-000000000001}", $"v2.33|Action=Allow|Active=TRUE|Dir=In|Protocol=17|App={Path.Combine(env.ProgramFilesX86, "Steam", "steam.exe")}|Name=Steam|"),
            ("CoreNet-DHCP-In", $"v2.33|Action=Allow|Active=TRUE|Dir=In|Protocol=17|LPort=68|App={Path.Combine(env.Windows, "system32", "svchost.exe")}|Name=@FirewallAPI.dll,-25301|EmbedCtxt=@FirewallAPI.dll,-25000|")));
    }

    public sealed class DemoSignatures : ISignatureChecker
    {
        public SignatureInfo Check(string path)
        {
            var name = Path.GetFileName(path).ToLowerInvariant();
            if (path.Contains(@"\Windows\", StringComparison.OrdinalIgnoreCase)) return new SignatureInfo(SignatureStatus.Microsoft, "Microsoft Windows");
            return name switch
            {
                "trayhelper.exe" => new SignatureInfo(SignatureStatus.Unsigned, null),
                "update.exe" or "discord.exe" => new SignatureInfo(SignatureStatus.Signed, "Discord Inc."),
                "slack.exe" => new SignatureInfo(SignatureStatus.Signed, "Slack Technologies, LLC"),
                "spotify.exe" => new SignatureInfo(SignatureStatus.Signed, "Spotify AB"),
                "steam.exe" => new SignatureInfo(SignatureStatus.Signed, "Valve Corp."),
                "zoomupdater.exe" or "zoom.exe" => new SignatureInfo(SignatureStatus.Signed, "Zoom Video Communications, Inc."),
                _ when name.StartsWith("rtk") => new SignatureInfo(SignatureStatus.Signed, "Realtek Semiconductor Corp."),
                _ when name.StartsWith("adobe") || name.StartsWith("agsservice") => new SignatureInfo(SignatureStatus.Signed, "Adobe Inc."),
                _ => new SignatureInfo(SignatureStatus.Signed, "Demo Publisher"),
            };
        }
    }

    /// <summary>Auto-start services. Start modes change when <see cref="DemoElevated"/> runs sc config.</summary>
    public sealed class DemoServices(PathEnvironment env) : IServiceSource
    {
        readonly object _lock = new();
        readonly Dictionary<string, string> _modes = new(StringComparer.OrdinalIgnoreCase)
        {
            ["AdobeARMservice"] = "Auto", ["AGSService"] = "Auto", ["RtkAudioUniversalService"] = "Auto", ["ZoomCptService"] = "Auto", ["Spooler"] = "Auto", ["WSearch"] = "Auto",
        };

        public IReadOnlyList<ServiceInfo> AutoStart()
        {
            var all = new[]
            {
                new ServiceInfo("AdobeARMservice", "Adobe Acrobat Update Service", "Auto", false, "Running",
                    $"\"{Path.Combine(env.ProgramFilesX86, "Common Files", "Adobe", "ARM", "1.0", "armsvc.exe")}\"", "Keeps Adobe Acrobat up to date."),
                new ServiceInfo("AGSService", "Adobe Genuine Software Integrity Service", "Auto", false, "Running",
                    $"\"{Path.Combine(env.ProgramFilesX86, "Common Files", "Adobe", "AdobeGCClient", "AGSService.exe")}\"", "Adobe Genuine Software Integrity Service"),
                new ServiceInfo("RtkAudioUniversalService", "Realtek Audio Universal Service", "Auto", false, "Running",
                    $"\"{Path.Combine(env.ProgramFiles, "Realtek", "Audio", "RtkAudUService64.exe")}\"", "Realtek Audio Universal Service"),
                new ServiceInfo("ZoomCptService", "Zoom Sharing Service", "Auto", true, "Stopped",
                    $"\"{Path.Combine(env.ProgramFilesX86, "Zoom", "CptService.exe")}\" -user_path \"{env.UserProfile}\"", null),
                new ServiceInfo("Spooler", "Print Spooler", "Auto", false, "Running", Path.Combine(env.Windows, "System32", "spoolsv.exe"), null),
                new ServiceInfo("WSearch", "Windows Search", "Auto", true, "Running", Path.Combine(env.Windows, "system32", "SearchIndexer.exe") + " /Embedding", null),
            };
            lock (_lock) return all.Where(s => _modes.TryGetValue(s.Name, out var m) && m == "Auto" && !_removed.Contains(s.Name)).ToList();
        }

        public void Set(string name, string startType)
        {
            lock (_lock) _modes[name] = startType == "auto" ? "Auto" : startType == "demand" ? "Manual" : "Disabled";
        }

        readonly HashSet<string> _removed = new(StringComparer.OrdinalIgnoreCase);
        readonly List<ServiceInfo> _added = [];

        /// <summary>Every demo service, any start mode (for trace scans).</summary>
        public IReadOnlyList<ServiceInfo> All()
        {
            var auto = AutoStart();
            var manual = new[]
            {
                new ServiceInfo("PSPUpdater", "PaintShop Trial Update Service", "Manual", false, "Stopped",
                    $"\"{Path.Combine(env.ProgramFilesX86, "Corel", "PaintShop Trial", "PSPUpdater.exe")}\"", null),
                new ServiceInfo("ZoomCptService", "Zoom Sharing Service", "Auto", true, "Stopped",
                    $"\"{Path.Combine(env.ProgramFilesX86, "Zoom", "CptService.exe")}\" -user_path \"{env.UserProfile}\"", null),
            };
            lock (_lock)
                return auto.Concat(manual).Concat(_added).GroupBy(x => x.Name, StringComparer.OrdinalIgnoreCase).Select(g => g.First())
                    .Where(x => !_removed.Contains(x.Name)).ToList();
        }

        public void Remove(string name) { lock (_lock) _removed.Add(name); }

        public void Create(ServiceInfo s) { lock (_lock) { _removed.Remove(s.Name); _added.Add(s); } }
    }

    public sealed class DemoServiceCatalog(DemoServices services) : IServiceCatalog
    {
        public IReadOnlyList<ServiceInfo> All() => services.All();
    }

    /// <summary>Elevated commands in demo mode: simulated on the demo registry, services and tasks; nothing else runs.</summary>
    public sealed class DemoElevated(DemoServices services, MemoryRegistry reg, DemoRunner runner) : IElevatedRunner
    {
        static string? Quoted(string script, string flag) =>
            System.Text.RegularExpressions.Regex.Match(script, "-" + flag + @" '([^']*)'") is { Success: true } m ? m.Groups[1].Value : null;

        public async Task<CommandResult> RunAsync(PrivilegedCommand command, CancellationToken ct = default)
        {
            await Task.Delay(600, ct);
            var script = command.Args.Count > 0 ? command.Args[^1] : "";
            switch (command.Id)
            {
                case "sc-config" when command.Args.Count >= 4:
                    services.Set(command.Args[1], command.Args[3]);
                    return new CommandResult(0, "[SC] ChangeServiceConfig SUCCESS", "");
                case "reg-import":
                {
                    var file = command.Args[1];
                    if (!Inside(file, AppServices.Current.DataDir)) return new CommandResult(1, "", "Outside the demo data.");
                    RegFile.Apply(reg, RegFile.Parse(File.ReadAllText(file)), _ => true);
                    return new CommandResult(0, "The operation completed successfully.", "");
                }
                case "service-remove" when Quoted(script, "Name") is { } name:
                    services.Remove(name);
                    return new CommandResult(0, "[SC] DeleteService SUCCESS", "");
                case "service-create" when Quoted(script, "Name") is { } name:
                    services.Create(new ServiceInfo(name, Quoted(script, "DisplayName") ?? name, "Manual", false, "Stopped", Quoted(script, "BinaryPathName"), null));
                    return new CommandResult(0, "", "");
                case "task-delete":
                    runner.DeleteTask(command.Args[2]);
                    return new CommandResult(0, "SUCCESS", "");
                case "task-create":
                    runner.RestoreTask(command.Args[2], File.ReadAllText(command.Args[4]));
                    return new CommandResult(0, "SUCCESS", "");
                case "firewall-remove" when Quoted(script, "Name") is { } id:
                    reg.DeleteValue(RegHive.LocalMachine, FirewallRule.RulesPath, id, RegView.Registry64);
                    return new CommandResult(0, "", "");
                case "reboot-delete-add" when command.Args.Count >= 3:
                    return AppsDemoTracing.RebootDeletes(reg, command.Args[2], add: true);
                case "reboot-delete-cancel" when command.Args.Count >= 3:
                    return AppsDemoTracing.RebootDeletes(reg, command.Args[2], add: false);
                case "firewall-add":
                {
                    var program = Quoted(script, "Program");
                    var name = Quoted(script, "DisplayName");
                    var dir = script.Contains("-Direction Outbound") ? "Out" : "In";
                    var proto = System.Text.RegularExpressions.Regex.Match(script, @"-Protocol (\w+)") is { Success: true } pm ? pm.Groups[1].Value : null;
                    proto = proto switch { "TCP" => "6", "UDP" => "17", _ => proto };
                    reg.Key(RegHive.LocalMachine, FirewallRule.RulesPath, RegView.Registry64, new Dictionary<string, object?>
                    {
                        ["{" + Guid.NewGuid().ToString().ToUpperInvariant() + "}"] = $"v2.33|Action=Allow|Active=TRUE|Dir={dir}|" + (proto != null ? $"Protocol={proto}|" : "") + $"App={program}|Name={name}|",
                    });
                    return new CommandResult(0, "", "");
                }
            }
            return new CommandResult(1, "", "Not available in demo mode.");
        }
    }

    /// <summary>
    /// "Installs" a demo program for Install and track: writes its folder, data, shortcuts and
    /// registry keys on the demo machine, as a real setup would.
    /// </summary>
    public sealed class DemoInstaller(MemoryRegistry reg, PathEnvironment env) : IUninstallLauncher
    {
        public const string Name = "Notepad Next";

        public async Task<(int? ExitCode, string? Error)> RunAsync(CommandParts command, CancellationToken ct = default)
        {
            await Task.Delay(1500, ct);
            var folder = Path.Combine(env.ProgramFiles, "NotepadNext");
            DemoSeeder.WriteFile(Path.Combine(folder, "NotepadNext.exe"), 3_000_000, 0);
            DemoSeeder.WriteFile(Path.Combine(folder, "uninstall.exe"), 200_000, 0);
            DemoSeeder.WriteFile(Path.Combine(folder, "plugins", "markdown.dll"), 400_000, 0);
            DemoSeeder.WriteFile(Path.Combine(env.RoamingAppData, "NotepadNext", "NotepadNext.ini"), 2_000, 0);
            var exe = Path.Combine(folder, "NotepadNext.exe");
            foreach (var lnk in new[] { Path.Combine(FolderIndex.StartMenu(env), "Notepad Next.lnk"), Path.Combine(env.Desktop, "Notepad Next.lnk") })
            {
                Directory.CreateDirectory(Path.GetDirectoryName(lnk)!);
                File.WriteAllText(lnk, DemoShortcuts.Content(exe));
            }
            reg.Key(RegHive.LocalMachine, UninstallEntryParser.UninstallPath + @"\NotepadNext", RegView.Registry64, new Dictionary<string, object?>
            {
                ["DisplayName"] = Name, ["Publisher"] = "Notepad Next contributors", ["DisplayVersion"] = "0.9",
                ["InstallLocation"] = folder, ["DisplayIcon"] = exe + ",0", ["UninstallString"] = $"\"{Path.Combine(folder, "uninstall.exe")}\"",
                ["InstallDate"] = DateTime.Now.ToString("yyyyMMdd"), ["EstimatedSize"] = 9_000,
            });
            reg.Key(RegHive.CurrentUser, @"Software\NotepadNext\NotepadNext", values: new Dictionary<string, object?> { ["Theme"] = "Light" });
            reg.Key(RegHive.CurrentUser, @"Software\Classes\NotepadNext.txt\shell\open\command", values: new Dictionary<string, object?> { [""] = $"\"{exe}\" \"%1\"" });
            // Values in keys that already existed (Install Tracker v2 records them one by one).
            reg.Key(RegHive.CurrentUser, @"Software\Microsoft\Windows\CurrentVersion\Run", values: new Dictionary<string, object?> { ["NotepadNextTray"] = $"\"{exe}\" --tray" });
            reg.Key(RegHive.CurrentUser, @"Software\Classes\.txt\OpenWithProgids", values: new Dictionary<string, object?> { ["NotepadNext.txt"] = "" });
            return (0, null);
        }
    }

    /// <summary>Canned winget / Chocolatey / schtasks output. Updated ids drop out of the next check.</summary>
    public sealed class DemoRunner(PathEnvironment env) : ICommandRunner
    {
        readonly HashSet<string> _updated = new(StringComparer.OrdinalIgnoreCase);

        public void MarkUpdated(string id) { lock (_updated) _updated.Add(id); }

        public async Task<CommandResult> RunAsync(string fileName, IReadOnlyList<string> args, TimeSpan? timeout = null, CancellationToken ct = default)
        {
            var exe = Path.GetFileNameWithoutExtension(fileName).ToLowerInvariant();
            await Task.Delay(exe == "winget" ? 1200 : 300, ct);
            lock (_updated)
            {
                return exe switch
                {
                    "winget" when args.Contains("upgrade") => new CommandResult(0, Winget(), ""),
                    "choco" when args.Contains("outdated") => new CommandResult(0, Choco(), ""),
                    "schtasks" => Tasks(args) is { Length: > 0 } t ? new CommandResult(0, t, "") : new CommandResult(1, "", "ERROR: The system cannot find the file specified."),
                    _ => new CommandResult(-1, "", "The system cannot find the file specified."),
                };
            }
        }

        string Winget()
        {
            var rows = new (string Name, string Id, string Cur, string Avail, string Src)[]
            {
                ("Obsidian", "Obsidian.Obsidian", "1.9.12", "1.10.3", "winget"),
                ("Microsoft Visual Studio Code (User)", "Microsoft.VisualStudioCode", "1.104.2", "1.107.0", "winget"),
                ("VLC media player", "VideoLAN.VLC", "3.0.21", "3.0.23", "winget"),
                ("Zoom Workplace", "Zoom.Zoom", "6.4.1", "6.6.10", "winget"),
                ("Git", "Git.Git", "2.48.1", "2.52.0", "winget"),
                ("WhatsApp", "9NKSQGP7F2NH", "2.2450.6.0", "2.2546.3.0", "msstore"),
            }.Where(r => !_updated.Contains(r.Id)).ToList();
            var explicitRows = new[] { ("Discord", "Discord.Discord", "1.0.9205", "1.0.9214", "winget") }.Where(r => !_updated.Contains(r.Item2)).ToList();
            var sb = new StringBuilder("   - \r   \\ \r");
            string Line(string a, string b, string c, string d, string e) => a.PadRight(38) + b.PadRight(28) + c.PadRight(12) + d.PadRight(12) + e;
            if (rows.Count > 0)
            {
                sb.Append(Line("Name", "Id", "Version", "Available", "Source")).Append("\r\n").Append(new string('-', 96)).Append("\r\n");
                foreach (var r in rows) sb.Append(Line(r.Name, r.Id, r.Cur, r.Avail, r.Src)).Append("\r\n");
                sb.Append($"{rows.Count} upgrades available.\r\n");
            }
            else sb.Append("No installed package found matching input criteria.\r\n");
            if (explicitRows.Count > 0)
            {
                sb.Append("\r\nThe following packages have an upgrade available, but require explicit targeting for upgrade:\r\n");
                sb.Append(Line("Name", "Id", "Version", "Available", "Source")).Append("\r\n").Append(new string('-', 96)).Append("\r\n");
                foreach (var r in explicitRows) sb.Append(Line(r.Item1, r.Item2, r.Item3, r.Item4, r.Item5)).Append("\r\n");
            }
            return sb.ToString();
        }

        string Choco() => _updated.Contains("nodejs-lts") ? "Chocolatey v2.4.1\n" : "Chocolatey v2.4.1\nnodejs-lts|20.18.0|22.12.0|false\npython312|3.12.6|3.12.8|true\n";

        readonly HashSet<string> _deletedTasks = new(StringComparer.OrdinalIgnoreCase);
        readonly Dictionary<string, string> _restoredTasks = new(StringComparer.OrdinalIgnoreCase);

        public void DeleteTask(string path) { lock (_updated) { _deletedTasks.Add(path); _restoredTasks.Remove(path); } }

        public void RestoreTask(string path, string xml) { lock (_updated) { _deletedTasks.Remove(path); _restoredTasks[path] = xml.Trim(); } }

        List<(string Path, string Xml)> TaskList()
        {
            string T(string path, bool enabled, string trigger, string command, string? args, string author, string? desc) =>
                $"<?xml version=\"1.0\" encoding=\"UTF-16\"?>\r\n<Task version=\"1.2\" xmlns=\"http://schemas.microsoft.com/windows/2004/02/mit/task\">" +
                $"<RegistrationInfo><Author>{author}</Author>{(desc != null ? $"<Description>{desc}</Description>" : "")}</RegistrationInfo>" +
                $"<Triggers><{trigger}><Enabled>true</Enabled></{trigger}></Triggers><Settings><Enabled>{(enabled ? "true" : "false")}</Enabled></Settings>" +
                $"<Actions Context=\"Author\"><Exec><Command>\"{command}\"</Command>{(args != null ? $"<Arguments>{args}</Arguments>" : "")}</Exec></Actions></Task>";
            var list = new List<(string, string)>
            {
                (@"\GoogleUpdateTaskMachineUA", T(@"\GoogleUpdateTaskMachineUA", true, "LogonTrigger", Path.Combine(env.ProgramFilesX86, "Google", "Update", "GoogleUpdate.exe"), "/ua /installsource scheduler", "Google LLC", "Keeps your Google software up to date.")),
                (@"\Adobe Acrobat Update Task", T(@"\Adobe Acrobat Update Task", true, "LogonTrigger", Path.Combine(env.ProgramFilesX86, "Common Files", "Adobe", "ARM", "1.0", "AdobeARM.exe"), null, "Adobe Systems Incorporated", "This task keeps your Adobe Reader and Acrobat applications up to date.")),
                (@"\OneDrive Reporting Task-S-1-5-21-1000", T(@"\OneDrive Reporting Task-S-1-5-21-1000", false, "BootTrigger", Path.Combine(env.LocalAppData, "Microsoft", "OneDrive", "OneDriveStandaloneUpdater.exe"), "/reporting", "Microsoft Corporation", null)),
                (@"\OldVendor\Launcher", T(@"\OldVendor\Launcher", true, "LogonTrigger", Path.Combine(env.ProgramFiles, "OldVendor", "launcher.exe"), "--tray", "OldVendor", null)),
                (@"\ZoomUpdateTaskUser-S-1-5-21-1000", T(@"\ZoomUpdateTaskUser-S-1-5-21-1000", true, "TimeTrigger", Path.Combine(env.ProgramFilesX86, "Zoom", "ZoomUpdater.exe"), "/check", "Zoom Video Communications, Inc.", null)),
                (@"\Microsoft\Windows\Defrag\ScheduledDefrag", T(@"\Microsoft\Windows\Defrag\ScheduledDefrag", true, "BootTrigger", Path.Combine(env.Windows, "system32", "defrag.exe"), "-c -h -o", "Microsoft Corporation", null)),
                (@"\Microsoft\Windows\WindowsUpdate\Scheduled Start", T(@"\Microsoft\Windows\WindowsUpdate\Scheduled Start", true, "LogonTrigger", Path.Combine(env.Windows, "system32", "sc.exe"), "start wuauserv", "Microsoft Corporation", null)),
            };
            list = list.Where(t => !_deletedTasks.Contains(t.Item1) && !_restoredTasks.ContainsKey(t.Item1)).ToList();
            list.AddRange(_restoredTasks.Select(kv => (kv.Key, kv.Value)));
            return list;
        }

        string Tasks(IReadOnlyList<string> args)
        {
            var list = TaskList();
            var tn = args.ToList().IndexOf("/tn");
            if (tn >= 0 && tn + 1 < args.Count)
                return list.FirstOrDefault(t => t.Path.Equals(args[tn + 1], StringComparison.OrdinalIgnoreCase)).Xml ?? "";
            var sb = new StringBuilder("\r\n<Tasks>\r\n");
            foreach (var (path, xml) in list) sb.Append("<!-- ").Append(path).Append(" -->\r\n").Append(xml).Append("\r\n\r\n");
            sb.Append("</Tasks>\r\n");
            return sb.ToString();
        }
    }

    /// <summary>"Runs" an update: waits, then the package drops out of the next check.</summary>
    public sealed class DemoUpdater(DemoRunner runner) : IPackageUpdater
    {
        public async Task<(int? ExitCode, string? Error)> RunAsync(CommandParts command, CancellationToken ct = default)
        {
            await Task.Delay(1500, ct);
            var parts = command.Arguments.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            var i = Array.IndexOf(parts, "--id");
            if (i >= 0 && i + 1 < parts.Length) runner.MarkUpdated(parts[i + 1]);
            else if (parts.Length >= 2 && parts[0] == "update") runner.MarkUpdated(parts[1]);
            return (0, null);
        }
    }
}
