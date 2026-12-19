using System.IO;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Journal;

namespace CleanAnalog.App.Modules.History;

/// <summary>Sample operations for the demo journal, written once when it is empty (demo mode only).</summary>
public static class HistoryDemo
{
    public static void EnsureSeeded(AppServices s)
    {
        if (!s.IsDemo) return;
        try
        {
            if (File.Exists(s.Journal.FilePath) && new FileInfo(s.Journal.FilePath).Length > 0) return;
        }
        catch { return; }
        var env = s.Env;
        var now = DateTimeOffset.Now;
        const long MB = 1_000_000;
        string L(params string[] parts) => Path.Combine([env.LocalAppData, .. parts]);
        string R(params string[] parts) => Path.Combine([env.RoamingAppData, .. parts]);
        string H(params string[] parts) => Path.Combine([env.UserProfile, .. parts]);

        var records = new List<OperationRecord>
        {
            new() { Module = "junk", Date = now.AddDays(-52), Mode = "trash", DryRun = true, Succeeded = 9, EstimatedBytes = 2_140 * MB,
                Paths = [L("Google", "Chrome", "User Data", "Default", "Cache"), L("npm-cache", "_cacache"), L("Temp", "setup-log-1.tmp"), R("Slack", "Cache"), R("Spotify", "Cache"), L("D3DSCache", "a1b2"), L("NVIDIA", "DXCache"), L("CrashDumps", "explorer.exe.1234.dmp"), L("pip", "Cache")] },
            new() { Module = "junk", Date = now.AddDays(-45), Mode = "trash", Succeeded = 6, EstimatedBytes = 1_860 * MB,
                Paths = [L("Google", "Chrome", "User Data", "Default", "Cache"), L("npm-cache", "_cacache"), R("Slack", "Cache"), R("Spotify", "Cache"), L("NVIDIA", "DXCache"), L("pip", "Cache")] },
            new() { Module = "largeFiles", Date = now.AddDays(-38), Mode = "trash", Succeeded = 2, EstimatedBytes = 5_300 * MB,
                Paths = [H("Videos", "Screen Recording 2025-03-02.mp4"), H("Downloads", "ubuntu-24.04-desktop-amd64.iso")] },
            new() { Module = "junk", Date = now.AddDays(-31), Mode = "delete", Succeeded = 3, EstimatedBytes = 1_310 * MB, MeasuredBytes = 1_290 * MB,
                Title = "Rebuildable caches", Paths = [L("npm-cache", "_cacache"), L("pip", "Cache"), L("go-build")] },
            new() { Module = "email", Date = now.AddDays(-24), Mode = "action", Succeeded = 412, EstimatedBytes = 25 * MB,
                Title = "Gmail · Unsubscribe and Archive · Daily Deals (412)", Paths = ["Gmail · Unsubscribe and Archive · deals@news.shopmart.com (412)"] },
            new() { Module = "downloads", Date = now.AddDays(-17), Mode = "trash", Succeeded = 4, Failed = 1, EstimatedBytes = 980 * MB,
                Paths = [H("Downloads", "ChromeSetup.exe"), H("Downloads", "VSCodeUserSetup-x64-1.95.exe"), H("Downloads", "Zoom_installer.msi"), H("Downloads", "node-v22.msi")],
                Errors = [new OperationError(H("Downloads", "Teams_windows_x64.exe"), "In use by another program")] },
            new() { Module = "duplicates", Date = now.AddDays(-9), Mode = "trash", DryRun = true, Succeeded = 14, EstimatedBytes = 640 * MB,
                Paths = Enumerable.Range(1, 14).Select(i => H("Pictures", "Camera Roll", $"IMG_20{i:00} (1).jpg")).ToList() },
            new() { Module = "junk", Date = now.AddDays(-3), Mode = "trash", Succeeded = 11, SkippedAdmin = 2, EstimatedBytes = 2_480 * MB,
                Paths = [L("Google", "Chrome", "User Data", "Default", "Cache"), L("Microsoft", "Edge", "User Data", "Default", "Cache"), R("Slack", "Cache"), R("discord", "Cache"), R("Code", "Cache"), R("Figma", "Cache"), L("CrashDumps", "explorer.exe.1234.dmp"), L("Microsoft", "Windows", "WER", "ReportArchive", "AppCrash_x"), L("D3DSCache", "a1b2"), L("Temp", "installer_cache"), L("Temp", "~DF1234.tmp")] },
            new() { Module = "maintenance", Date = now.AddDays(-2), Mode = "action", Succeeded = 1, Title = "Flush DNS cache", Paths = ["ipconfig.exe /flushdns"] },
            new() { Module = "email", Date = now.AddDays(-1), Mode = "action", DryRun = true, Succeeded = 288, EstimatedBytes = 16 * MB,
                Title = "Gmail · Move to Trash · LinkedIn (288)", Paths = ["Gmail · Move to Trash · messages-noreply@linkedin.com (288)"] },
            new() { Module = "junk", Date = now.AddHours(-3), Mode = "trash", DryRun = true, Succeeded = 18, EstimatedBytes = 4_870 * MB,
                Paths = [L("Google", "Chrome", "User Data", "Default", "Cache"), L("npm-cache", "_cacache"), L("pip", "Cache"), H(".gradle", "caches")] },
        };
        foreach (var r in records) s.Journal.Append(r);
    }
}
