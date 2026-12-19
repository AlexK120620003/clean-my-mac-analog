using System.Runtime.InteropServices;
using CleanAnalog.Core.DiskHistory;
using CleanAnalog.Core.DiskMap;
using Microsoft.Win32;
using Microsoft.Win32.SafeHandles;

namespace CleanAnalog.Platform.DiskMap;

/// <summary>File id and link count via GetFileInformationByHandle (attributes access only, never reads data).</summary>
public sealed class WindowsFileIdentity : IFileIdentity
{
    public FileId? Get(string path)
    {
        using var h = DiskNative.CreateFileW(path, 0x80 /* FILE_READ_ATTRIBUTES */, 0x7 /* share all */, IntPtr.Zero, 3 /* OPEN_EXISTING */,
            0x02000000 /* BACKUP_SEMANTICS */ | 0x00200000 /* OPEN_REPARSE_POINT */, IntPtr.Zero);
        if (h.IsInvalid) return null;
        if (!DiskNative.GetFileInformationByHandle(h, out var info)) return null;
        return new FileId(info.VolumeSerialNumber, ((ulong)info.FileIndexHigh << 32) | info.FileIndexLow, (int)info.NumberOfLinks);
    }
}

/// <summary>Cluster size of a volume, for estimating size on disk without a call per file.</summary>
public static class VolumeCluster
{
    public static long Of(string path)
    {
        var root = Path.GetPathRoot(path);
        if (root == null) return 4096;
        return DiskNative.GetDiskFreeSpaceW(root, out var spc, out var bps, out _, out _) ? (long)spc * bps : 4096;
    }
}

/// <summary>Mains or battery, via GetSystemPowerStatus. Battery saver counts as battery.</summary>
public sealed class WindowsPowerSource : IPowerSource
{
    public bool OnBattery()
    {
        if (!DiskNative.GetSystemPowerStatus(out var s)) return false;
        return s.ACLineStatus == 0 || s.SystemStatusFlag == 1;
    }
}

/// <summary>Low I/O and CPU priority for the current thread while the daily folder check walks.</summary>
public static class BackgroundPriority
{
    public static void Set(bool on)
    {
        try { DiskNative.SetThreadPriority(DiskNative.GetCurrentThread(), on ? 0x00010000 : 0x00020000); } catch { }
    }
}

/// <summary>
/// Whether NTFS updates last-access times. When it does not, "last opened" can only come from
/// the last write. Reads HKLM\SYSTEM\CurrentControlSet\Control\FileSystem (no admin needed).
/// </summary>
public static class LastAccessSetting
{
    public static bool UpdatesEnabled()
    {
        try
        {
            using var k = Registry.LocalMachine.OpenSubKey(@"SYSTEM\CurrentControlSet\Control\FileSystem");
            if (k?.GetValue("NtfsDisableLastAccessUpdate") is not int v) return true;
            return (v & 1) == 0;
        }
        catch { return true; }
    }
}

internal static class DiskNative
{
    [StructLayout(LayoutKind.Sequential)]
    public struct BY_HANDLE_FILE_INFORMATION
    {
        public uint FileAttributes;
        public System.Runtime.InteropServices.ComTypes.FILETIME CreationTime, LastAccessTime, LastWriteTime;
        public uint VolumeSerialNumber, FileSizeHigh, FileSizeLow, NumberOfLinks, FileIndexHigh, FileIndexLow;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct SYSTEM_POWER_STATUS
    {
        public byte ACLineStatus, BatteryFlag, BatteryLifePercent, SystemStatusFlag;
        public int BatteryLifeTime, BatteryFullLifeTime;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr security, uint creation, uint flags, IntPtr template);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool GetFileInformationByHandle(SafeFileHandle h, out BY_HANDLE_FILE_INFORMATION info);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool GetDiskFreeSpaceW(string root, out uint sectorsPerCluster, out uint bytesPerSector, out uint freeClusters, out uint totalClusters);

    [DllImport("kernel32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool GetSystemPowerStatus(out SYSTEM_POWER_STATUS status);

    [DllImport("kernel32.dll")]
    public static extern IntPtr GetCurrentThread();

    [DllImport("kernel32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool SetThreadPriority(IntPtr thread, int priority);
}
