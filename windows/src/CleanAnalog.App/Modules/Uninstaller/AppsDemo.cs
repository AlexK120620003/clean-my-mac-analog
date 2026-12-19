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
            foreach (var a in Apps(env))
            {
                var path = a.Hive == RegHive.CurrentUser ? @"Software\Microsoft\Windows\CurrentVersion\Uninstall\" + a.Key : UninstallEntryParser.UninstallPath + "\\" + a.Key;
                var values = reg.Values(a.Hive, path, a.View);
                if (values == null) continue;
                var cmd = UninstallCommandBuilder.For(UninstallEntryParser.Parse(a.Key, values, a.Hive, a.View)!, env);
                if (cmd == null || cmd.FileName != command.FileName || cmd.Arguments != command.Arguments) continue;
                reg.DeleteKey(a.Hive, path, a.View);
                if (a.Folder != null && PathUtilInside(a.Folder, env.SystemDrive) && Directory.Exists(a.Folder))
                {
                    // A real uninstaller leaves something behind now and then; so does this one.
                    foreach (var f in Directory.EnumerateFiles(a.Folder, "*", SearchOption.AllDirectories).ToList())
                        if (!f.EndsWith(".log", StringComparison.OrdinalIgnoreCase)) File.Delete(f);
                    if (!Directory.EnumerateFileSystemEntries(a.Folder, "*", SearchOption.AllDirectories).Any(File.Exists))
                        Directory.Delete(a.Folder, true);
                }
                return (0, null);
            }
            return (1, "The demo uninstaller did not recognise this program.");
        }

        static bool PathUtilInside(string path, string root) =>
            Path.GetFullPath(path).StartsWith(Path.GetFullPath(root).TrimEnd('\\') + "\\", StringComparison.OrdinalIgnoreCase);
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
            lock (_lock) return all.Where(s => _modes.TryGetValue(s.Name, out var m) && m == "Auto").ToList();
        }

        public void Set(string name, string startType)
        {
            lock (_lock) _modes[name] = startType == "auto" ? "Auto" : startType == "demand" ? "Manual" : "Disabled";
        }
    }

    /// <summary>Elevated commands in demo mode: only sc config is simulated, nothing else runs.</summary>
    public sealed class DemoElevated(DemoServices services) : IElevatedRunner
    {
        public async Task<CommandResult> RunAsync(PrivilegedCommand command, CancellationToken ct = default)
        {
            await Task.Delay(600, ct);
            if (command.Id == "sc-config" && command.Args.Count >= 4)
            {
                services.Set(command.Args[1], command.Args[3]);
                return new CommandResult(0, "[SC] ChangeServiceConfig SUCCESS", "");
            }
            return new CommandResult(1, "", "Not available in demo mode.");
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
                    "schtasks" => new CommandResult(0, Tasks(), ""),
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

        string Tasks()
        {
            string T(string path, bool enabled, string trigger, string command, string? args, string author, string? desc) =>
                $"<!-- {path} -->\r\n<?xml version=\"1.0\" encoding=\"UTF-16\"?>\r\n<Task version=\"1.2\" xmlns=\"http://schemas.microsoft.com/windows/2004/02/mit/task\">" +
                $"<RegistrationInfo><Author>{author}</Author>{(desc != null ? $"<Description>{desc}</Description>" : "")}</RegistrationInfo>" +
                $"<Triggers><{trigger}><Enabled>true</Enabled></{trigger}></Triggers><Settings><Enabled>{(enabled ? "true" : "false")}</Enabled></Settings>" +
                $"<Actions Context=\"Author\"><Exec><Command>\"{command}\"</Command>{(args != null ? $"<Arguments>{args}</Arguments>" : "")}</Exec></Actions></Task>\r\n\r\n";
            var sb = new StringBuilder("\r\n<Tasks>\r\n");
            sb.Append(T(@"\GoogleUpdateTaskMachineUA", true, "LogonTrigger", Path.Combine(env.ProgramFilesX86, "Google", "Update", "GoogleUpdate.exe"), "/ua /installsource scheduler", "Google LLC", "Keeps your Google software up to date."));
            sb.Append(T(@"\Adobe Acrobat Update Task", true, "LogonTrigger", Path.Combine(env.ProgramFilesX86, "Common Files", "Adobe", "ARM", "1.0", "AdobeARM.exe"), null, "Adobe Systems Incorporated", "This task keeps your Adobe Reader and Acrobat applications up to date."));
            sb.Append(T(@"\OneDrive Reporting Task-S-1-5-21-1000", false, "BootTrigger", Path.Combine(env.LocalAppData, "Microsoft", "OneDrive", "OneDriveStandaloneUpdater.exe"), "/reporting", "Microsoft Corporation", null));
            sb.Append(T(@"\OldVendor\Launcher", true, "LogonTrigger", Path.Combine(env.ProgramFiles, "OldVendor", "launcher.exe"), "--tray", "OldVendor", null));
            sb.Append(T(@"\Microsoft\Windows\Defrag\ScheduledDefrag", true, "BootTrigger", Path.Combine(env.Windows, "system32", "defrag.exe"), "-c -h -o", "Microsoft Corporation", null));
            sb.Append(T(@"\Microsoft\Windows\WindowsUpdate\Scheduled Start", true, "LogonTrigger", Path.Combine(env.Windows, "system32", "sc.exe"), "start wuauserv", "Microsoft Corporation", null));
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
