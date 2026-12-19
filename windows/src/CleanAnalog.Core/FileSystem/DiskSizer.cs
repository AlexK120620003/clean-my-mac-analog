namespace CleanAnalog.Core.FileSystem;

/// <summary>Size on disk of one file. The Windows implementation uses GetCompressedFileSize + cluster rounding.</summary>
public interface IAllocatedSize
{
    long OfFile(string path, long logicalLength);
}

/// <summary>Fallback: logical length rounded up to 4 KB clusters.</summary>
public sealed class RoundedAllocatedSize : IAllocatedSize
{
    public long OfFile(string path, long logicalLength) => logicalLength <= 0 ? 0 : (logicalLength + 4095) / 4096 * 4096;
}

public sealed record SizeResult(long Bytes, int Files, bool HadErrors, DateTime NewestWriteUtc);

/// <summary>
/// Sums sizes on disk under a folder. Never follows reparse points (junctions, symlinks,
/// mount points); unreadable subfolders are noted, not fatal.
/// </summary>
public sealed class DirectorySizer
{
    readonly IAllocatedSize _alloc;
    public DirectorySizer(IAllocatedSize alloc) { _alloc = alloc; }

    static readonly EnumerationOptions Enum = new()
    {
        IgnoreInaccessible = false,
        RecurseSubdirectories = false,
        AttributesToSkip = 0,
        ReturnSpecialDirectories = false,
    };

    public SizeResult Measure(string path, CancellationToken ct = default)
    {
        try
        {
            var attrs = File.GetAttributes(path);
            if ((attrs & FileAttributes.Directory) == 0)
            {
                var fi = new FileInfo(path);
                return new SizeResult(_alloc.OfFile(path, fi.Length), 1, false, fi.LastWriteTimeUtc);
            }
            if ((attrs & FileAttributes.ReparsePoint) != 0) return new SizeResult(0, 0, false, DateTime.MinValue);
        }
        catch { return new SizeResult(0, 0, true, DateTime.MinValue); }

        long total = 0; int files = 0; bool errors = false; var newest = DateTime.MinValue;
        var stack = new Stack<string>();
        stack.Push(path);
        while (stack.Count > 0)
        {
            if (ct.IsCancellationRequested) break;
            var dir = stack.Pop();
            IEnumerable<FileSystemInfo> entries;
            try { entries = new DirectoryInfo(dir).EnumerateFileSystemInfos("*", Enum).ToList(); }
            catch { errors = true; continue; }
            foreach (var e in entries)
            {
                if ((e.Attributes & FileAttributes.ReparsePoint) != 0) continue;
                if (e is DirectoryInfo d) { stack.Push(d.FullName); continue; }
                if (e is FileInfo f)
                {
                    total += _alloc.OfFile(f.FullName, f.Length);
                    files++;
                    if (f.LastWriteTimeUtc > newest) newest = f.LastWriteTimeUtc;
                }
            }
        }
        return new SizeResult(total, files, errors, newest);
    }
}
