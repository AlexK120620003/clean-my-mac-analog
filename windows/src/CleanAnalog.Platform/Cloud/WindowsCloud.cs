using System.Runtime.InteropServices;
using System.Security.Principal;
using CleanAnalog.Core.Cloud;
using Microsoft.Win32;

namespace CleanAnalog.Platform.Cloud;

/// <summary>
/// Cloud folders of the current user: sync roots registered with the Cloud Files API
/// (HKLM\...\Explorer\SyncRootManager\&lt;id&gt;\UserSyncRoots\&lt;SID&gt;), plus OneDrive, Dropbox and
/// Google Drive locations providers publish themselves.
/// </summary>
public sealed class WindowsCloudRoots : ICloudRootSource
{
    public IReadOnlyList<CloudRoot> Roots()
    {
        var roots = new List<CloudRoot>();
        string? sid = null;
        try { using var id = WindowsIdentity.GetCurrent(); sid = id.User?.Value; } catch { }
        foreach (var hive in new[] { Registry.LocalMachine, Registry.CurrentUser })
        {
            try
            {
                using var mgr = hive.OpenSubKey(@"SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\SyncRootManager");
                if (mgr == null) continue;
                foreach (var name in mgr.GetSubKeyNames())
                {
                    if (sid != null && name.Contains("!S-1-", StringComparison.Ordinal) && !name.Contains(sid, StringComparison.OrdinalIgnoreCase)) continue;
                    using var k = mgr.OpenSubKey(name + "\\UserSyncRoots");
                    if (k == null) continue;
                    foreach (var v in k.GetValueNames())
                    {
                        if (sid != null && !string.Equals(v, sid, StringComparison.OrdinalIgnoreCase)) continue;
                        if (k.GetValue(v) is not string path || path.Length < 4) continue;
                        var (provider, account) = CloudScanner.ParseSyncRootId(name);
                        roots.Add(new CloudRoot(provider, account, path));
                    }
                }
            }
            catch { }
        }
        foreach (var (env, account) in new[] { ("OneDriveConsumer", "Personal"), ("OneDriveCommercial", "Work or school"), ("OneDrive", null as string) })
        {
            var p = Environment.GetEnvironmentVariable(env);
            if (!string.IsNullOrEmpty(p) && Directory.Exists(p)) roots.Add(new CloudRoot("OneDrive", account, p));
        }
        // Dropbox publishes its folder in info.json; without Files On-Demand (or Dropbox's own stubs) files are plain.
        try
        {
            foreach (var dir in new[] { Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData) })
            {
                var info = Path.Combine(dir, "Dropbox", "info.json");
                if (!File.Exists(info)) continue;
                using var doc = System.Text.Json.JsonDocument.Parse(File.ReadAllText(info));
                foreach (var acct in doc.RootElement.EnumerateObject())
                    if (acct.Value.TryGetProperty("path", out var p) && p.GetString() is { Length: > 3 } path)
                        roots.Add(new CloudRoot("Dropbox", acct.Name == "personal" ? "Personal" : acct.Name == "business" ? "Business" : acct.Name, path));
            }
        }
        catch { }
        var icloud = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "iCloudDrive");
        if (Directory.Exists(icloud)) roots.Add(new CloudRoot("iCloud Drive", null, icloud));
        // Google Drive for desktop streams a virtual drive; its cache is managed in its own settings.
        var drivefs = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Google", "DriveFS");
        if (Directory.Exists(drivefs))
            roots.Add(new CloudRoot("Google Drive", "Local cache", drivefs, UsesPlaceholders: false,
                Note: "Google Drive streams files from a virtual drive. Its local cache is managed in Google Drive's own settings."));
        return CloudScanner.Distinct(roots);
    }
}

/// <summary>Enumerates with FindFirstFileEx (attributes and reparse tag), sizes on disk from GetCompressedFileSize. Never opens file data.</summary>
public sealed class WindowsCloudFileSystem : ICloudFileSystem
{
    public IEnumerable<CloudEntry> List(string directory)
    {
        var list = new List<CloudEntry>();
        var h = CloudNative.FindFirstFileExW(Path.Combine(directory, "*"), 1 /*FindExInfoBasic*/, out var data, 0, IntPtr.Zero, 2 /*LARGE_FETCH*/);
        if (h == new IntPtr(-1))
        {
            var err = Marshal.GetLastWin32Error();
            if (err is 2 or 18) return list; // not found, no more files
            if (err == 5) throw new UnauthorizedAccessException(directory);
            throw new IOException($"Cannot list {directory} ({err})");
        }
        try
        {
            do
            {
                var name = data.cFileName;
                if (name is "." or "..") continue;
                var attrs = data.dwFileAttributes;
                bool isDir = (attrs & CloudAttributes.Directory) != 0;
                var full = Path.Combine(directory, name);
                // Follow only cloud placeholders among reparse points (never junctions or symlinks).
                if ((attrs & CloudAttributes.ReparsePoint) != 0 && !IsCloudTag(data.dwReserved0)) continue;
                long logical = ((long)data.nFileSizeHigh << 32) | data.nFileSizeLow;
                long allocated = 0;
                if (!isDir && (attrs & (CloudAttributes.RecallOnDataAccess | CloudAttributes.Offline)) == 0)
                {
                    uint low = Interop.Native.GetCompressedFileSizeW(full, out uint high);
                    allocated = low == 0xFFFFFFFF && Marshal.GetLastWin32Error() != 0 ? logical : ((long)high << 32) | low;
                    allocated = (allocated + 4095) / 4096 * 4096;
                }
                list.Add(new CloudEntry(full, isDir, attrs, logical, allocated));
            } while (CloudNative.FindNextFileW(h, out data));
        }
        finally { CloudNative.FindClose(h); }
        return list;
    }

    /// <summary>IO_REPARSE_TAG_CLOUD and its numbered variants (0x9000001A, 0x9000101A ... 0x9000F01A).</summary>
    public static bool IsCloudTag(uint tag) => (tag & 0xFFFF0FFF) == 0x9000001A;
}

/// <summary>"Free up space": clear Pinned, set Unpinned, like File Explorer's command. The provider then dehydrates the file.</summary>
public sealed class WindowsCloudActions : ICloudFileActions
{
    const uint Settable = 0x1 | 0x2 | 0x4 | 0x20 | 0x80 | 0x100 | 0x2000 | CloudAttributes.Pinned | CloudAttributes.Unpinned;

    public string? FreeUp(string path)
    {
        var attrs = CloudNative.GetFileAttributesW(path);
        if (attrs == 0xFFFFFFFF) return "The file is no longer there.";
        var target = CloudAttributes.FreeUpAttributes(attrs) & Settable;
        if (target == 0) target = 0x80; // NORMAL
        if (!CloudNative.SetFileAttributesW(path, target))
            return $"Windows refused the change (error {Marshal.GetLastWin32Error()}). Nothing changed.";
        return null;
    }

    public uint? Attributes(string path)
    {
        var a = CloudNative.GetFileAttributesW(path);
        return a == 0xFFFFFFFF ? null : a;
    }

    public bool? IsInSync(string path)
    {
        try
        {
            var h = CloudNative.FindFirstFileExW(path, 1, out var data, 0, IntPtr.Zero, 0);
            if (h == new IntPtr(-1)) return null;
            CloudNative.FindClose(h);
            var state = CloudNative.CfGetPlaceholderStateFromFindData(ref data);
            if (state == 0xFFFFFFFF /*INVALID*/) return null;
            if ((state & 0x1) == 0) return null; // not a placeholder
            return (state & 0x8) != 0; // CF_PLACEHOLDER_STATE_IN_SYNC
        }
        catch (DllNotFoundException) { return null; }
        catch (EntryPointNotFoundException) { return null; }
    }
}

internal static class CloudNative
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct WIN32_FIND_DATAW
    {
        public uint dwFileAttributes;
        public System.Runtime.InteropServices.ComTypes.FILETIME ftCreationTime;
        public System.Runtime.InteropServices.ComTypes.FILETIME ftLastAccessTime;
        public System.Runtime.InteropServices.ComTypes.FILETIME ftLastWriteTime;
        public uint nFileSizeHigh;
        public uint nFileSizeLow;
        public uint dwReserved0;
        public uint dwReserved1;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string cFileName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 14)] public string cAlternateFileName;
        // Not part of the Win32 struct on desktop, but harmless padding.
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern IntPtr FindFirstFileExW(string lpFileName, int fInfoLevelId, out WIN32_FIND_DATAW lpFindFileData, int fSearchOp, IntPtr lpSearchFilter, int dwAdditionalFlags);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool FindNextFileW(IntPtr hFindFile, out WIN32_FIND_DATAW lpFindFileData);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool FindClose(IntPtr hFindFile);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern uint GetFileAttributesW(string lpFileName);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool SetFileAttributesW(string lpFileName, uint dwFileAttributes);

    [DllImport("cldapi.dll", CharSet = CharSet.Unicode)]
    public static extern uint CfGetPlaceholderStateFromFindData(ref WIN32_FIND_DATAW findData);
}
