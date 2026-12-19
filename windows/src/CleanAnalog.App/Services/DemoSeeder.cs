using System.IO;
using System.Reflection;
using CleanAnalog.Core.Paths;

namespace CleanAnalog.App.Services;

/// <summary>
/// Adds sample files for one module to the demo machine. Implement it in a module folder;
/// <see cref="DemoSeeder"/> finds every implementation by reflection. Seeding must only write
/// inside <paramref name="env"/> paths (all of them live under the demo root).
/// </summary>
public interface IDemoSeed
{
    void Seed(PathEnvironment env);
}

/// <summary>Builds the fake machine for Settings > Advanced > Demo data. Nothing real is scanned or touched.</summary>
public static class DemoSeeder
{
    const int Version = 1;

    public static void EnsureSeeded(PathEnvironment env)
    {
        if (!env.IsDemo) throw new InvalidOperationException("Demo seeding only runs on the demo environment.");
        var marker = Path.Combine(env.SystemDrive, ".seeded");
        if (File.Exists(marker) && File.ReadAllText(marker).Trim() == Version.ToString()) return;
        if (Directory.Exists(env.SystemDrive)) Directory.Delete(env.SystemDrive, true);
        Directory.CreateDirectory(env.SystemDrive);
        foreach (var d in new[] { env.Documents, env.Desktop, env.Downloads, env.Pictures, env.Videos, env.Music, env.Temp, env.ProgramFiles, env.Windows })
            Directory.CreateDirectory(d);

        SeedJunk(env);
        foreach (var t in typeof(DemoSeeder).Assembly.GetTypes())
        {
            if (t.IsAbstract || !typeof(IDemoSeed).IsAssignableFrom(t)) continue;
            try { ((IDemoSeed)Activator.CreateInstance(t)!).Seed(env); } catch { }
        }
        File.WriteAllText(marker, Version.ToString());
    }

    /// <summary>Writes a file of the given size (sparse content), creating folders, with an optional age.</summary>
    public static string WriteFile(string path, long bytes, int ageDays = 0)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        using (var fs = new FileStream(path, FileMode.Create, FileAccess.Write))
        {
            // Write real bytes so the size on disk matches (capped to keep the sandbox small on disk).
            var chunk = new byte[64 * 1024];
            Random.Shared.NextBytes(chunk);
            long left = Math.Min(bytes, 8L * 1024 * 1024);
            while (left > 0) { var n = (int)Math.Min(chunk.Length, left); fs.Write(chunk, 0, n); left -= n; }
            if (bytes > fs.Length) fs.SetLength(bytes);
        }
        if (ageDays > 0)
        {
            var t = DateTime.Now.AddDays(-ageDays);
            File.SetLastWriteTime(path, t);
            File.SetCreationTime(path, t);
            File.SetLastAccessTime(path, t);
        }
        return path;
    }

    static void SeedJunk(PathEnvironment env)
    {
        const long MB = 1_000_000;
        WriteFile(Path.Combine(env.Temp, "setup-log-1.tmp"), 12 * MB, 10);
        WriteFile(Path.Combine(env.Temp, "~DF1234.tmp"), 3 * MB, 20);
        WriteFile(Path.Combine(env.Temp, "installer_cache", "pkg.bin"), 40 * MB, 15);
        WriteFile(Path.Combine(env.Temp, "fresh.tmp"), 1 * MB, 0);
        foreach (var (app, size) in new[] { ("Slack", 310L), ("discord", 220L), ("Spotify", 640L), ("Code", 180L), ("Figma", 95L) })
        {
            WriteFile(Path.Combine(env.RoamingAppData, app, "Cache", "Cache_Data", "data_1"), size * MB, 2);
            WriteFile(Path.Combine(env.RoamingAppData, app, "Code Cache", "js", "index"), size / 5 * MB, 2);
            WriteFile(Path.Combine(env.RoamingAppData, app, "settings.json"), 2000, 2);
        }
        WriteFile(Path.Combine(env.LocalAppData, "Google", "Chrome", "User Data", "Default", "Cache", "Cache_Data", "f_000001"), 730 * MB, 1);
        WriteFile(Path.Combine(env.LocalAppData, "Microsoft", "Edge", "User Data", "Default", "Cache", "Cache_Data", "f_000001"), 210 * MB, 1);
        WriteFile(Path.Combine(env.LocalAppData, "Mozilla", "Firefox", "Profiles", "x1y2.default-release", "cache2", "entries", "A1"), 96 * MB, 1);
        WriteFile(Path.Combine(env.LocalAppData, "CrashDumps", "explorer.exe.1234.dmp"), 85 * MB, 30);
        WriteFile(Path.Combine(env.LocalAppData, "Microsoft", "Windows", "WER", "ReportArchive", "AppCrash_x", "Report.wer"), 4 * MB, 40);
        WriteFile(Path.Combine(env.LocalAppData, "Microsoft", "Windows", "Explorer", "thumbcache_256.db"), 120 * MB, 3);
        WriteFile(Path.Combine(env.LocalAppData, "D3DSCache", "a1b2", "shader.idx"), 150 * MB, 5);
        WriteFile(Path.Combine(env.LocalAppData, "NVIDIA", "DXCache", "cache.bin"), 260 * MB, 5);
        WriteFile(Path.Combine(env.LocalAppData, "npm-cache", "_cacache", "content-v2", "sha512", "aa"), 900 * MB, 5);
        WriteFile(Path.Combine(env.LocalAppData, "pip", "Cache", "http-v2", "a"), 350 * MB, 5);
        WriteFile(Path.Combine(env.UserProfile, ".nuget", "packages", "newtonsoft.json", "13.0.3", "lib.dll"), 45 * MB, 60);
        WriteFile(Path.Combine(env.UserProfile, ".nuget", "packages", "microsoft.extensions.logging", "9.0.0", "lib.dll"), 12 * MB, 60);
        WriteFile(Path.Combine(env.UserProfile, ".gradle", "caches", "modules-2", "files"), 1200 * MB, 30);
        WriteFile(Path.Combine(env.LocalAppData, "go-build", "00", "a"), 410 * MB, 7);
        WriteFile(Path.Combine(env.LocalAppData, "Microsoft", "VisualStudio", "17.0_abc", "ComponentModelCache", "cache.bin"), 60 * MB, 7);
        var backup = Path.Combine(env.RoamingAppData, "Apple Computer", "MobileSync", "Backup", "00008110-001A2B3C4D5E");
        WriteFile(Path.Combine(backup, "Manifest.db"), 4600 * MB, 90);
        File.WriteAllText(Path.Combine(backup, "Info.plist"),
            """<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>Device Name</key><string>Alex's iPhone</string><key>Last Backup Date</key><date>2026-09-12T18:20:00Z</date></dict></plist>""");
        WriteFile(Path.Combine(env.Windows, "SoftwareDistribution", "Download", "a1b2c3", "update.cab"), 820 * MB, 20);
        WriteFile(Path.Combine(env.Windows, "Temp", "old.log"), 30 * MB, 20);
        WriteFile(Path.Combine(env.SystemDrive, "Windows.old", "Windows", "System32", "big.dll"), 2000 * MB, 120);
    }
}
