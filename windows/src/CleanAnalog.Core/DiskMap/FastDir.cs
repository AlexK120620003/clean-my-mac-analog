using System.IO.Enumeration;
using CleanAnalog.Core.FileSystem;

namespace CleanAnalog.Core.DiskMap;

/// <summary>One directory entry, read without allocating a FileInfo.</summary>
public readonly record struct FsEntry(
    string Name,
    bool IsDirectory,
    FileAttributes Attributes,
    long Length,
    DateTime CreatedUtc,
    DateTime ModifiedUtc,
    DateTime AccessedUtc)
{
    public bool IsReparsePoint => (Attributes & FileAttributes.ReparsePoint) != 0;
    public bool IsHidden => (Attributes & FileAttributes.Hidden) != 0;
    public bool IsSystem => (Attributes & FileAttributes.System) != 0;
}

/// <summary>
/// Fast, non-recursive directory listing (FindFirstFileEx under the hood). Throws
/// <see cref="UnauthorizedAccessException"/> / <see cref="IOException"/> for unreadable folders
/// so callers can report them as "No access" instead of "empty".
/// </summary>
public static class FastDir
{
    static readonly EnumerationOptions Options = new()
    {
        IgnoreInaccessible = false,
        RecurseSubdirectories = false,
        AttributesToSkip = 0,
        ReturnSpecialDirectories = false,
        BufferSize = 64 * 1024,
    };

    public static List<FsEntry> List(string dir)
    {
        var list = new List<FsEntry>();
        var e = new FileSystemEnumerable<FsEntry>(dir,
            (ref FileSystemEntry x) => new FsEntry(x.FileName.ToString(), x.IsDirectory, x.Attributes, x.Length,
                x.CreationTimeUtc.UtcDateTime, x.LastWriteTimeUtc.UtcDateTime, x.LastAccessTimeUtc.UtcDateTime), Options);
        foreach (var item in e) list.Add(item);
        return list;
    }
}

/// <summary>
/// Size on disk without one system call per file: plain files are their length rounded to the
/// cluster; compressed, sparse and cloud placeholder files ask the OS (<see cref="IAllocatedSize"/>).
/// </summary>
public sealed class AllocationEstimator
{
    readonly IAllocatedSize _alloc;
    readonly long _cluster;

    public AllocationEstimator(IAllocatedSize alloc, long clusterBytes = 4096)
    {
        _alloc = alloc;
        _cluster = Math.Max(512, clusterBytes);
    }

    const FileAttributes Special = FileAttributes.Compressed | FileAttributes.SparseFile | FileAttributes.ReparsePoint
        | FileAttributes.Offline | (FileAttributes)0x00400000 /* RECALL_ON_DATA_ACCESS */ | (FileAttributes)0x00040000 /* RECALL_ON_OPEN */;

    public long Of(string fullPath, in FsEntry e)
    {
        if (e.Length <= 0) return 0;
        if ((e.Attributes & Special) != 0) return _alloc.OfFile(fullPath, e.Length);
        return (e.Length + _cluster - 1) / _cluster * _cluster;
    }
}

/// <summary>Identity of a file on its volume, to count hard links once.</summary>
public readonly record struct FileId(ulong Volume, ulong Index, int Links);

/// <summary>Reads the file id (Windows: GetFileInformationByHandle). Null when unknown.</summary>
public interface IFileIdentity
{
    FileId? Get(string path);
}

public sealed class NoFileIdentity : IFileIdentity
{
    public FileId? Get(string path) => null;
}
