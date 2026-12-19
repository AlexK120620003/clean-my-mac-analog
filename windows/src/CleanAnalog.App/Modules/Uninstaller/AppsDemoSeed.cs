using System.IO;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Apps;
using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Startup;

namespace CleanAnalog.App.Modules.Uninstaller;

/// <summary>
/// Demo files for Uninstaller, Leftovers and Startup Items: install folders, app data of installed
/// and long-gone programs, Start menu shortcuts and the Startup folder. Has its own marker, so it
/// also runs on a demo machine seeded before these modules existed.
/// </summary>
public sealed class AppsDemoSeed : IDemoSeed
{
    const string Version = "2";
    static readonly object Lock = new();

    public static void EnsureSeeded(PathEnvironment env)
    {
        if (!env.IsDemo) return;
        lock (Lock)
        {
            var marker = Path.Combine(env.SystemDrive, ".seeded-apps");
            if (File.Exists(marker) && File.ReadAllText(marker).Trim() == Version) return;
            new AppsDemoSeed().Seed(env);
        }
    }

    public void Seed(PathEnvironment env)
    {
        if (!env.IsDemo) throw new InvalidOperationException("Demo seeding only runs on the demo environment.");
        const long KB = 1000, MB = 1_000_000;
        string W(string path, long bytes, int ageDays = 0) => DemoSeeder.WriteFile(path, bytes, ageDays);
        void Lnk(string path, string target, int ageDays = 0)
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllText(path, AppsDemo.DemoShortcuts.Content(target));
            if (ageDays > 0) File.SetLastWriteTime(path, DateTime.Now.AddDays(-ageDays));
        }

        // Installed programs: their files, uninstallers and a log that uninstallers tend to leave.
        foreach (var a in AppsDemo.Apps(env))
        {
            if (a.Folder == null || a.Exe == null) continue;
            W(Path.Combine(a.Folder, a.Exe), 2 * MB, a.InstalledDaysAgo);
            W(Path.Combine(a.Folder, a.Name == "Steam" ? "uninstall.exe" : "unins000.exe"), 300 * KB, a.InstalledDaysAgo);
            W(Path.Combine(a.Folder, "resources", "app.bin"), Math.Min(a.SizeKb, 60_000) * KB / 20, a.InstalledDaysAgo);
        }
        W(Path.Combine(env.ProgramFiles, "VideoLAN", "VLC", "install.log"), 40 * KB, 640);
        W(Path.Combine(env.LocalAppData, "Figma", "install.log"), 20 * KB, 90);
        W(Path.Combine(env.LocalAppData, "Discord", "Update.exe"), 1 * MB, 300);
        W(Path.Combine(env.RoamingAppData, "Spotify", "Spotify.exe"), 2 * MB, 200);
        W(Path.Combine(env.ProgramFilesX86, "Zoom", "ZoomUpdater.exe"), 1 * MB, 150);
        W(Path.Combine(env.ProgramFilesX86, "Zoom", "CptService.exe"), 1 * MB, 150);
        W(Path.Combine(env.ProgramFiles, "Realtek", "Audio", "RtkAudUService64.exe"), 1 * MB, 500);
        W(Path.Combine(env.Windows, "System32", "SecurityHealthSystray.exe"), 100 * KB, 300);
        W(Path.Combine(env.Windows, "System32", "spoolsv.exe"), 100 * KB, 300);
        W(Path.Combine(env.Windows, "System32", "SearchIndexer.exe"), 100 * KB, 300);
        W(Path.Combine(env.Windows, "System32", "defrag.exe"), 100 * KB, 300);
        W(Path.Combine(env.Windows, "System32", "sc.exe"), 100 * KB, 300);
        W(Path.Combine(env.ProgramFilesX86, "Common Files", "Adobe", "ARM", "1.0", "armsvc.exe"), 300 * KB, 300);
        W(Path.Combine(env.ProgramFilesX86, "Common Files", "Adobe", "ARM", "1.0", "AdobeARM.exe"), 1 * MB, 300);
        W(Path.Combine(env.ProgramFilesX86, "Google", "Update", "GoogleUpdate.exe"), 300 * KB, 300);
        W(Path.Combine(env.LocalAppData, "Microsoft", "OneDrive", "OneDriveStandaloneUpdater.exe"), 2 * MB, 30);
        W(Path.Combine(env.ProgramData, "Package Cache", "{A1B2C3D4-0000-4000-8000-000000000140}", "VC_redist.x64.exe"), 1 * MB, 400);
        W(Path.Combine(env.ProgramFilesX86, "Microsoft", "Edge", "Application", "131.0.2903.70", "Installer", "setup.exe"), 1 * MB, 30);
        // Adobe's AGSService.exe and OldTrayHelper / OldVendor launcher are missing on purpose.

        // Data of installed programs (System Junk already added caches for Slack, Discord, Spotify, Code and Figma).
        W(Path.Combine(env.RoamingAppData, "obsidian", "obsidian.json"), 4 * KB, 1);
        W(Path.Combine(env.RoamingAppData, "obsidian", "IndexedDB", "app_obsidian.md_0.indexeddb.leveldb", "000003.log"), 18 * MB, 1);
        W(Path.Combine(env.RoamingAppData, "vlc", "vlc-qt-interface.ini"), 6 * KB, 210);
        W(Path.Combine(env.RoamingAppData, "vlc", "art", "artistalbum", "cover.jpg"), 3 * MB, 210);
        W(Path.Combine(env.RoamingAppData, "Zoom", "data", "zoomus.enc.db"), 22 * MB, 120);
        W(Path.Combine(env.RoamingAppData, "Zoom", "logs", "zoom_stdout_stderr.log"), 4 * MB, 120);
        W(Path.Combine(env.RoamingAppData, "7-Zip", "history.dat"), 2 * KB, 33);
        W(Path.Combine(env.LocalAppData, "Steam", "htmlcache", "Cache", "data_1"), 60 * MB, 400);
        W(Path.Combine(env.RoamingAppData, "Figma", "settings.json"), 3 * KB, 75);
        W(Path.Combine(env.LocalAppData, "Zoom Video Communications", "installer.log"), 300 * KB, 150);

        var menu = FolderIndex.StartMenu(env);
        var common = FolderIndex.CommonStartMenu(env);
        Lnk(Path.Combine(menu, "Obsidian.lnk"), Path.Combine(env.ProgramFiles, "Obsidian", "Obsidian.exe"), 210);
        Lnk(Path.Combine(menu, "Slack Technologies Inc", "Slack.lnk"), Path.Combine(env.LocalAppData, "slack", "slack.exe"), 400);
        Lnk(Path.Combine(menu, "Discord Inc", "Discord.lnk"), Path.Combine(env.LocalAppData, "Discord", "Update.exe"), 300);
        Lnk(Path.Combine(menu, "Figma.lnk"), Path.Combine(env.LocalAppData, "Figma", "Figma.exe"), 90);
        Lnk(Path.Combine(menu, "Visual Studio Code", "Visual Studio Code.lnk"), Path.Combine(env.LocalAppData, "Programs", "Microsoft VS Code", "Code.exe"), 520);
        Lnk(Path.Combine(common, "VideoLAN", "VLC media player.lnk"), Path.Combine(env.ProgramFiles, "VideoLAN", "VLC", "vlc.exe"), 640);
        Lnk(Path.Combine(common, "7-Zip", "7-Zip File Manager.lnk"), Path.Combine(env.ProgramFiles, "7-Zip", "7zFM.exe"), 700);
        Lnk(Path.Combine(common, "Zoom", "Zoom Workplace.lnk"), Path.Combine(env.ProgramFilesX86, "Zoom", "Zoom.exe"), 150);

        // A program whose uninstaller is gone (Forced removal), and desktop shortcuts.
        var psp = Path.Combine(env.ProgramFilesX86, "Corel", "PaintShop Trial");
        W(Path.Combine(psp, "PaintShop.exe"), 24 * MB, 420);
        W(Path.Combine(psp, "Languages", "en.dll"), 2 * MB, 420);
        W(Path.Combine(psp, "PSPUpdater.exe"), 1 * MB, 420);
        W(Path.Combine(env.RoamingAppData, "Corel", "PaintShop Trial", "prefs.xml"), 6 * KB, 410);
        W(Path.Combine(env.ProgramFiles, "VideoLAN", "VLC", "axvlc.dll"), 1 * MB, 640);
        Lnk(Path.Combine(env.Desktop, "PaintShop Trial.lnk"), Path.Combine(psp, "PaintShop.exe"), 420);
        Lnk(Path.Combine(env.Desktop, "VLC media player.lnk"), Path.Combine(env.ProgramFiles, "VideoLAN", "VLC", "vlc.exe"), 640);
        Lnk(Path.Combine(env.Desktop, "Zoom Workplace.lnk"), Path.Combine(env.ProgramFilesX86, "Zoom", "Zoom.exe"), 150);

        // Startup folders.
        Lnk(Path.Combine(StartupScanner.UserStartupFolder(env), "Obsidian Sync Helper.lnk"), Path.Combine(env.ProgramFiles, "Obsidian", "Obsidian.exe"), 100);
        Lnk(Path.Combine(StartupScanner.UserStartupFolder(env), "Backup Agent.lnk"), Path.Combine(env.ProgramFiles, "OldBackup", "agent.exe"), 380);
        W(Path.Combine(StartupScanner.UserStartupFolder(env), "desktop.ini"), 200, 380);
        Lnk(Path.Combine(StartupScanner.CommonStartupFolder(env), "Realtek Audio Console.lnk"), Path.Combine(env.ProgramFiles, "Realtek", "Audio", "RtkAudUService64.exe"), 500);

        // Long-gone programs (App Leftovers).
        W(Path.Combine(env.RoamingAppData, "Evernote", "conduit-storage", "https%3A%2F%2Fwww.evernote.com", "UDB-User1+RemoteGraph.sql"), 120 * MB, 240);
        W(Path.Combine(env.RoamingAppData, "Evernote", "logs", "main.log"), 6 * MB, 240);
        W(Path.Combine(env.LocalAppData, "Evernote", "updater", "pending.bin"), 80 * MB, 240);
        W(Path.Combine(env.RoamingAppData, "Skype", "skype-preferences.json"), 20 * KB, 400);
        W(Path.Combine(env.RoamingAppData, "Skype", "Cache", "data_1"), 40 * MB, 400);
        W(Path.Combine(env.LocalAppData, "Skype", "Apps", "Skype.exe.config"), 4 * KB, 400);
        W(Path.Combine(env.LocalAppData, "Programs", "Notion", "resources", "app.asar"), 90 * MB, 300);
        W(Path.Combine(env.LocalAppData, "Packages", "Clipchamp.Clipchamp_yxz26nhyzhsrt", "LocalState", "EBWebView", "Default", "IndexedDB", "x.leveldb"), 110 * MB, 200);
        W(Path.Combine(env.LocalAppData, "Packages", "Clipchamp.Clipchamp_yxz26nhyzhsrt", "Settings", "settings.dat"), 8 * KB, 200);
        W(Path.Combine(env.LocalAppData, "Packages", "SpotifyAB.SpotifyMusic_zpdnekdrzrea0", "LocalState", "prefs"), 2 * KB, 2);
        Lnk(Path.Combine(menu, "Audacity.lnk"), Path.Combine(env.ProgramFiles, "Audacity", "Audacity.exe"), 260);
        Lnk(Path.Combine(menu, "Evernote", "Evernote.lnk"), Path.Combine(env.LocalAppData, "Programs", "Evernote", "Evernote.exe"), 240);
        W(Path.Combine(env.RoamingAppData, "audacity", "audacity.cfg"), 12 * KB, 260);
        W(Path.Combine(env.RoamingAppData, "StardewValley", "Saves", "Farm_31415", "Farm_31415"), 2 * MB, 330);
        W(Path.Combine(env.RoamingAppData, "StardewValley", "ErrorLogs", "SMAPI-latest.txt"), 200 * KB, 330);
        W(Path.Combine(env.ProgramData, "OldVendor", "Logs", "service.log"), 25 * MB, 380);
        W(Path.Combine(env.RoamingAppData, "PhotoTool", "thumbs.db"), 30 * MB, 150);
        W(Path.Combine(env.LocalAppData, "OldTrayHelper", "trayhelper.ini"), 2 * KB, 500);

        // Folder times follow their newest file, as on a real disk.
        foreach (var root in new[] { env.RoamingAppData, env.LocalAppData, Path.Combine(env.LocalAppData, "Packages"), Path.Combine(env.LocalAppData, "Programs"), env.ProgramData, menu })
        {
            if (!Directory.Exists(root)) continue;
            foreach (var dir in Directory.GetDirectories(root))
            {
                try
                {
                    var newest = Directory.EnumerateFiles(dir, "*", SearchOption.AllDirectories).Select(File.GetLastWriteTime).DefaultIfEmpty(DateTime.Now).Max();
                    Directory.SetLastWriteTime(dir, newest);
                }
                catch { }
            }
        }
        File.WriteAllText(Path.Combine(env.SystemDrive, ".seeded-apps"), Version);
    }
}
