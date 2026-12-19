using System.IO;
using System.Runtime.InteropServices;
using CleanAnalog.App.Services;
using CleanAnalog.Core.DiskMap;
using CleanAnalog.Core.FileSystem;
using CleanAnalog.Platform.DiskMap;
using Microsoft.Win32.SafeHandles;

namespace CleanAnalog.App.Modules.SpaceMap;

/// <summary>Shared disk helpers for Large Files, Duplicates, Space Map and Disk History.</summary>
internal static class DiskKit
{
    static AppServices S => AppServices.Current;

    /// <summary>
    /// Size on disk. Demo files are sparse (to keep the sandbox small), so demo mode counts their
    /// length instead, which is what the demo means to show.
    /// </summary>
    public static AllocationEstimator Alloc(string path) =>
        S.IsDemo ? new AllocationEstimator(new RoundedAllocatedSize(), 4096) : new AllocationEstimator(S.Alloc, VolumeCluster.Of(path));

    public static IFileIdentity Ids => new WindowsFileIdentity();

    public static DiskWalker Walker(string path) => new(Alloc(path), Ids);

    /// <summary>Writes a demo file: a little real content, the rest a sparse hole that takes no disk space.</summary>
    public static string WriteSparse(string path, long bytes, int ageDays = 0, int contentSeed = -1, int realBytes = 256 * 1024)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        using (var fs = new FileStream(path, FileMode.Create, FileAccess.ReadWrite))
        {
            var chunk = new byte[Math.Min(realBytes, Math.Max(1, (int)Math.Min(bytes, int.MaxValue)))];
            (contentSeed >= 0 ? new Random(contentSeed) : Random.Shared).NextBytes(chunk);
            fs.Write(chunk, 0, chunk.Length);
            if (bytes > chunk.Length)
            {
                MakeSparse(fs.SafeFileHandle);
                fs.SetLength(bytes);
            }
        }
        if (ageDays > 0)
        {
            var t = DateTime.Now.AddDays(-ageDays);
            File.SetCreationTime(path, t);
            File.SetLastWriteTime(path, t);
            File.SetLastAccessTime(path, t);
        }
        return path;
    }

    /// <summary>
    /// Runs a module's demo seed once per demo machine. The shared seeder only re-seeds when its
    /// version changes, so a demo folder made by an older build would otherwise miss these files.
    /// </summary>
    public static void EnsureDemo(IDemoSeed seed, string key)
    {
        if (!S.IsDemo) return;
        var marker = Path.Combine(S.Env.SystemDrive, ".seeded-" + key);
        if (File.Exists(marker)) return;
        try
        {
            seed.Seed(S.Env);
            File.WriteAllText(marker, "1");
        }
        catch { }
    }

    static void MakeSparse(SafeFileHandle h)
    {
        try { DeviceIoControl(h, 0x000900C4 /* FSCTL_SET_SPARSE */, IntPtr.Zero, 0, IntPtr.Zero, 0, out _, IntPtr.Zero); } catch { }
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool DeviceIoControl(SafeFileHandle h, uint code, IntPtr inBuf, int inSize, IntPtr outBuf, int outSize, out int returned, IntPtr overlapped);
}
