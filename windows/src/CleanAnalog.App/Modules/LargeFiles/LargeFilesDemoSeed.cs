using System.IO;
using CleanAnalog.App.Modules.SpaceMap;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Paths;

namespace CleanAnalog.App.Modules.LargeFiles;

/// <summary>Big old files in the demo user folder (sparse, so the sandbox stays small on disk).</summary>
public sealed class LargeFilesDemoSeed : IDemoSeed
{
    const long MB = 1_000_000;

    public void Seed(PathEnvironment env)
    {
        var home = env.UserProfile;
        DiskKit.WriteSparse(Path.Combine(env.Videos, "Wedding 2019 - full edit.mp4"), 6800 * MB, 1600);
        DiskKit.WriteSparse(Path.Combine(env.Videos, "Screen recordings", "Demo call 2025-03-14.mkv"), 2300 * MB, 280);
        DiskKit.WriteSparse(Path.Combine(env.Videos, "GoPro", "GX010042.MP4"), 3900 * MB, 420);
        DiskKit.WriteSparse(Path.Combine(env.Downloads, "Win11_24H2_English_x64.iso"), 5400 * MB, 330);
        DiskKit.WriteSparse(Path.Combine(env.Downloads, "ubuntu-24.04-desktop-amd64.iso"), 5800 * MB, 210);
        DiskKit.WriteSparse(Path.Combine(env.Downloads, "VSCodeUserSetup-x64-1.96.msi"), 98 * MB, 120);
        DiskKit.WriteSparse(Path.Combine(env.Downloads, "photos-backup-2022.zip"), 1700 * MB, 700);
        DiskKit.WriteSparse(Path.Combine(env.Documents, "Virtual Machines", "Windows Dev", "Windows Dev.vhdx"), 24000 * MB, 190);
        DiskKit.WriteSparse(Path.Combine(env.Documents, "Taxes", "2023 scans.pdf"), 140 * MB, 600);
        DiskKit.WriteSparse(Path.Combine(env.Documents, "Design", "Brand book v3.psd"), 820 * MB, 95);
        DiskKit.WriteSparse(Path.Combine(env.Pictures, "RAW", "DSC09812.ARW"), 62 * MB, 40);
        DiskKit.WriteSparse(Path.Combine(env.Music, "Live sets", "Set at Fabric.wav"), 1100 * MB, 900);
        DiskKit.WriteSparse(Path.Combine(home, "source", "repos", "game", "Build", "game-win64.zip"), 2600 * MB, 12);
        DiskKit.WriteSparse(Path.Combine(home, "big-loose-file.bin"), 450 * MB, 60); // straight in the user folder: Protected
        // Not searched: AppData and dot folders.
        DiskKit.WriteSparse(Path.Combine(home, ".ollama", "models", "blobs", "sha256-llama3"), 4700 * MB, 30);
        File.WriteAllText(Path.Combine(env.SystemDrive, ".seeded-largeFiles"), "1");
    }
}

/// <summary>
/// Files on the demo machine's fake data drive D: (a sandbox folder next to the demo machine; no
/// real drive is made). Includes folders the search must skip, and a file straight in the root.
/// </summary>
public sealed class LargeFilesDriveDemoSeed : IDemoSeed
{
    const long MB = 1_000_000;

    public void Seed(PathEnvironment env) => EnsureSeeded(env);

    public static void EnsureSeeded(PathEnvironment env)
    {
        if (!env.IsDemo) return;
        var d = Core.Drives.DemoDriveList.DemoDataRoot(env);
        var marker = Path.Combine(d, ".seeded");
        if (File.Exists(marker)) return;
        try
        {
            Directory.CreateDirectory(d);
            DiskKit.WriteSparse(Path.Combine(d, "Movies", "Interstellar (2014) 2160p.mkv"), 31200 * MB, 900);
            DiskKit.WriteSparse(Path.Combine(d, "Movies", "Home videos", "Italy trip 2021.mp4"), 4800 * MB, 1200);
            DiskKit.WriteSparse(Path.Combine(d, "Backups", "old-laptop-2020.zip"), 58000 * MB, 1500);
            DiskKit.WriteSparse(Path.Combine(d, "Backups", "phone-photos-2023.7z"), 9100 * MB, 420);
            DiskKit.WriteSparse(Path.Combine(d, "ISO", "Windows10_22H2.iso"), 5800 * MB, 1100);
            DiskKit.WriteSparse(Path.Combine(d, "VMs", "Ubuntu Dev", "Ubuntu Dev.vdi"), 38000 * MB, 260);
            DiskKit.WriteSparse(Path.Combine(d, "Photos", "RAW 2022", "DSC04411.ARW"), 64 * MB, 700);
            DiskKit.WriteSparse(Path.Combine(d, "Music", "FLAC", "Pink Floyd - The Wall.flac"), 860 * MB, 2000);
            DiskKit.WriteSparse(Path.Combine(d, "Recording 2024-11-02.mov"), 2200 * MB, 40); // straight in the root: Protected
            // Skipped: system, app and recycle folders, and the page file.
            DiskKit.WriteSparse(Path.Combine(d, "$Recycle.Bin", "S-1-5-21-demo", "$RX1Y2Z3.mkv"), 3000 * MB, 10);
            DiskKit.WriteSparse(Path.Combine(d, "System Volume Information", "{3808876b-c176-4e48-b7ae-04046e6cc752}"), 6000 * MB, 5);
            DiskKit.WriteSparse(Path.Combine(d, "SteamLibrary", "steamapps", "common", "Cyberpunk 2077", "archive", "pc", "content", "basegame_4_gamedata.archive"), 12000 * MB, 300);
            DiskKit.WriteSparse(Path.Combine(d, "pagefile.sys"), 8000 * MB, 1);
            File.WriteAllText(marker, "1");
        }
        catch { }
    }
}
