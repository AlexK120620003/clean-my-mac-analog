namespace CleanAnalog.Core.Removal;

/// <summary>Where an item ended up in the Recycle Bin, so Undo can put it back.</summary>
public sealed record RecycledEntry(string OriginalPath, string? BinDataPath, string? BinInfoPath, DateTimeOffset DeletedAt);

/// <summary>The Recycle Bin (Windows) or a fake bin (tests and demo mode).</summary>
public interface IRecycleBin
{
    /// <summary>Moves a file or folder to the bin. Throws on failure.</summary>
    RecycledEntry Recycle(string path);
    /// <summary>Puts an entry back where it was. False when it is no longer in the bin or the place is taken.</summary>
    bool Restore(RecycledEntry entry);
    /// <summary>Total size of the bins on all fixed drives, if known.</summary>
    long? QueryTotalSize();
    /// <summary>Opens the bin in Explorer (Reveal in Recycle Bin).</summary>
    void Reveal();
}

/// <summary>Permanent deletion and free-space measurement.</summary>
public interface IFileDeleter
{
    /// <summary>Deletes for good. Links (symlinks, junctions) are removed as links, never followed.</summary>
    void DeletePermanently(string path);
}

public interface IVolumeInfo
{
    /// <summary>Free bytes on the volume that holds <paramref name="path"/>.</summary>
    long? FreeBytes(string path);
}

/// <summary>Default deleter: never follows reparse points.</summary>
public sealed class FileDeleter : IFileDeleter
{
    public void DeletePermanently(string path)
    {
        var attrs = File.GetAttributes(path);
        if ((attrs & FileAttributes.ReparsePoint) != 0)
        {
            // A symlink or junction: remove the link itself.
            if ((attrs & FileAttributes.Directory) != 0) Directory.Delete(path, recursive: false);
            else File.Delete(path);
            return;
        }
        if ((attrs & FileAttributes.Directory) != 0)
        {
            DeleteTree(new DirectoryInfo(path));
        }
        else
        {
            if ((attrs & FileAttributes.ReadOnly) != 0) File.SetAttributes(path, attrs & ~FileAttributes.ReadOnly);
            File.Delete(path);
        }
    }

    static void DeleteTree(DirectoryInfo dir)
    {
        foreach (var entry in dir.EnumerateFileSystemInfos())
        {
            if ((entry.Attributes & FileAttributes.ReparsePoint) != 0)
            {
                if (entry is DirectoryInfo d) d.Delete(false); else entry.Delete();
                continue;
            }
            if (entry is DirectoryInfo sub) DeleteTree(sub);
            else
            {
                if ((entry.Attributes & FileAttributes.ReadOnly) != 0) entry.Attributes &= ~FileAttributes.ReadOnly;
                entry.Delete();
            }
        }
        dir.Delete(false);
    }
}

public sealed class DriveVolumeInfo : IVolumeInfo
{
    public long? FreeBytes(string path)
    {
        try
        {
            var root = Path.GetPathRoot(path);
            if (root == null) return null;
            return new DriveInfo(root).AvailableFreeSpace;
        }
        catch { return null; }
    }
}

/// <summary>
/// A bin that moves items into a folder. Used by tests and demo mode so nothing real is touched.
/// </summary>
public sealed class FolderRecycleBin : IRecycleBin
{
    readonly string _dir;
    public FolderRecycleBin(string dir) { _dir = dir; Directory.CreateDirectory(dir); }

    public RecycledEntry Recycle(string path)
    {
        var target = Path.Combine(_dir, Guid.NewGuid().ToString("N")[..12] + "_" + Path.GetFileName(path));
        if (Directory.Exists(path)) Directory.Move(path, target);
        else File.Move(path, target);
        return new RecycledEntry(path, target, null, DateTimeOffset.Now);
    }

    public bool Restore(RecycledEntry entry)
    {
        if (entry.BinDataPath == null) return false;
        if (File.Exists(entry.OriginalPath) || Directory.Exists(entry.OriginalPath)) return false;
        Directory.CreateDirectory(Path.GetDirectoryName(entry.OriginalPath)!);
        if (Directory.Exists(entry.BinDataPath)) Directory.Move(entry.BinDataPath, entry.OriginalPath);
        else if (File.Exists(entry.BinDataPath)) File.Move(entry.BinDataPath, entry.OriginalPath);
        else return false;
        return true;
    }

    public long? QueryTotalSize()
    {
        try { return new DirectoryInfo(_dir).EnumerateFiles("*", SearchOption.AllDirectories).Sum(f => f.Length); }
        catch { return null; }
    }

    public void Reveal() { }
}

/// <summary>Empties the Recycle Bin of one drive (permanent).</summary>
public interface IRecycleBinEmptier
{
    /// <summary>Size and item count of the bin on a drive ("C:\").</summary>
    (long Bytes, long Items)? Query(string driveRoot);
    void Empty(string driveRoot);
}
