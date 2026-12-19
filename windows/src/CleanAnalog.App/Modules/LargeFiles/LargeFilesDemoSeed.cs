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
