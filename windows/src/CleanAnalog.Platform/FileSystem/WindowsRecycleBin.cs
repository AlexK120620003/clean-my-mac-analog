using System.Diagnostics;
using System.Security.Principal;
using System.Text;
using CleanAnalog.Core.Removal;
using CleanAnalog.Platform.Interop;

namespace CleanAnalog.Platform.FileSystem;

/// <summary>
/// The real Windows Recycle Bin. Items go in through the shell (FOF_ALLOWUNDO), so Explorer's
/// own "Restore" works too. For Undo we find the $I/$R pair the shell created in
/// X:\$Recycle.Bin\&lt;SID&gt; and move the data back ourselves.
/// </summary>
public sealed class WindowsRecycleBin : IRecycleBin, IRecycleBinEmptier
{
    readonly string _sid = WindowsIdentity.GetCurrent().User?.Value ?? "";

    /// <summary>
    /// Only local fixed drives have a Recycle Bin. On USB sticks, memory cards and network shares
    /// the shell would delete for good, so nothing is removed there.
    /// </summary>
    public static bool HasRecycleBin(string path)
    {
        try
        {
            var root = Path.GetPathRoot(path);
            if (string.IsNullOrEmpty(root) || root.StartsWith(@"\\")) return false;
            var d = new DriveInfo(root);
            return d.IsReady && d.DriveType == DriveType.Fixed;
        }
        catch { return false; }
    }

    public RecycledEntry Recycle(string path)
    {
        if (!HasRecycleBin(path))
            throw new IOException("This drive has no Recycle Bin (USB, card or network drive), so it was left in place");
        var before = DateTimeOffset.Now.AddSeconds(-2);
        var op = new Native.SHFILEOPSTRUCT
        {
            wFunc = Native.FO_DELETE,
            pFrom = path + "\0\0",
            // WANTNUKEWARNING: if Windows can't recycle it (too big for the bin), it asks instead of deleting for good.
            fFlags = (ushort)(Native.FOF_ALLOWUNDO | Native.FOF_NOCONFIRMATION | Native.FOF_WANTNUKEWARNING | Native.FOF_SILENT | Native.FOF_NOERRORUI),
        };
        int rc = Native.SHFileOperation(ref op);
        if (rc != 0 || op.fAnyOperationsAborted)
            throw new IOException(rc == 0x78 || rc == 5 ? "Permission denied" : $"Could not move to the Recycle Bin (code 0x{rc:X})", rc);
        if (File.Exists(path) || Directory.Exists(path))
            throw new IOException("Windows did not move it to the Recycle Bin (it may be too large for the bin or in use)");

        var (info, data) = FindEntry(path, before);
        return new RecycledEntry(path, data, info, DateTimeOffset.Now);
    }

    public bool Restore(RecycledEntry entry)
    {
        if (entry.BinDataPath == null) return false;
        if (File.Exists(entry.OriginalPath) || Directory.Exists(entry.OriginalPath)) return false;
        var parent = Path.GetDirectoryName(entry.OriginalPath);
        if (parent != null) Directory.CreateDirectory(parent);
        if (Directory.Exists(entry.BinDataPath)) Directory.Move(entry.BinDataPath, entry.OriginalPath);
        else if (File.Exists(entry.BinDataPath)) File.Move(entry.BinDataPath, entry.OriginalPath);
        else return false;
        try { if (entry.BinInfoPath != null) File.Delete(entry.BinInfoPath); } catch { }
        return true;
    }

    public long? QueryTotalSize()
    {
        var info = new Native.SHQUERYRBINFO { cbSize = System.Runtime.InteropServices.Marshal.SizeOf<Native.SHQUERYRBINFO>() };
        return Native.SHQueryRecycleBin(null, ref info) == 0 ? info.i64Size : null;
    }

    public void Reveal()
    {
        try { Process.Start(new ProcessStartInfo("explorer.exe", "shell:RecycleBinFolder") { UseShellExecute = true }); } catch { }
    }

    public (long Bytes, long Items)? Query(string driveRoot)
    {
        var info = new Native.SHQUERYRBINFO { cbSize = System.Runtime.InteropServices.Marshal.SizeOf<Native.SHQUERYRBINFO>() };
        return Native.SHQueryRecycleBin(driveRoot, ref info) == 0 ? (info.i64Size, info.i64NumItems) : null;
    }

    public void Empty(string driveRoot)
    {
        int rc = Native.SHEmptyRecycleBin(IntPtr.Zero, driveRoot, Native.SHERB_NOCONFIRMATION | Native.SHERB_NOPROGRESSUI | Native.SHERB_NOSOUND);
        // S_OK, or E_UNEXPECTED when the bin is already empty.
        if (rc != 0 && rc != unchecked((int)0x8000FFFF)) throw new IOException($"Could not empty the Recycle Bin (0x{rc:X})");
    }

    /// <summary>Finds the newest $I file whose recorded original path matches.</summary>
    (string? Info, string? Data) FindEntry(string originalPath, DateTimeOffset notBefore)
    {
        try
        {
            var root = Path.GetPathRoot(originalPath);
            if (root == null || _sid.Length == 0) return (null, null);
            var bin = Path.Combine(root, "$Recycle.Bin", _sid);
            if (!Directory.Exists(bin)) return (null, null);
            string? best = null; DateTime bestTime = DateTime.MinValue;
            foreach (var i in Directory.EnumerateFiles(bin, "$I*"))
            {
                var rec = ReadInfoFile(i);
                if (rec == null) continue;
                if (!string.Equals(rec.Value.Path, originalPath, StringComparison.OrdinalIgnoreCase)) continue;
                if (rec.Value.Deleted < notBefore.UtcDateTime.AddMinutes(-1)) continue;
                if (rec.Value.Deleted > bestTime) { bestTime = rec.Value.Deleted; best = i; }
            }
            if (best == null) return (null, null);
            var data = Path.Combine(bin, "$R" + Path.GetFileName(best)[2..]);
            return (best, data);
        }
        catch { return (null, null); }
    }

    /// <summary>Parses a $I file (version 1: fixed 520-byte path; version 2: length-prefixed path).</summary>
    public static (string Path, long Size, DateTime Deleted)? ReadInfoFile(string file)
    {
        try
        {
            var b = File.ReadAllBytes(file);
            if (b.Length < 24) return null;
            long version = BitConverter.ToInt64(b, 0);
            long size = BitConverter.ToInt64(b, 8);
            var deleted = DateTime.FromFileTimeUtc(BitConverter.ToInt64(b, 16));
            string path;
            if (version == 2)
            {
                int len = BitConverter.ToInt32(b, 24);
                path = Encoding.Unicode.GetString(b, 28, Math.Min(len * 2, b.Length - 28)).TrimEnd('\0');
            }
            else
            {
                path = Encoding.Unicode.GetString(b, 24, Math.Min(520, b.Length - 24)).TrimEnd('\0');
            }
            return (path, size, deleted);
        }
        catch { return null; }
    }
}
