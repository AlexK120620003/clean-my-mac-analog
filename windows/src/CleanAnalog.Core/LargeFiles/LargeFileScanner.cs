using CleanAnalog.Core.DiskMap;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Safety;

namespace CleanAnalog.Core.LargeFiles;

/// <summary>File kinds of the Large & Old Files filter (by extension).</summary>
public enum FileKind { Video, Image, Archive, DiskImage, Document, Other }

public static class FileKinds
{
    static readonly Dictionary<string, FileKind> ByExt = Build();

    static Dictionary<string, FileKind> Build()
    {
        var d = new Dictionary<string, FileKind>(StringComparer.OrdinalIgnoreCase);
        void Add(FileKind k, params string[] exts) { foreach (var e in exts) d["." + e] = k; }
        Add(FileKind.Video, "mp4", "mov", "mkv", "avi", "wmv", "m4v", "webm", "flv", "mpg", "mpeg", "mts", "m2ts", "3gp", "vob", "ts");
        Add(FileKind.Image, "jpg", "jpeg", "png", "gif", "bmp", "tif", "tiff", "heic", "heif", "webp", "raw", "cr2", "cr3", "nef", "arw", "dng", "orf", "rw2", "psb", "exr", "hdr");
        Add(FileKind.Archive, "zip", "7z", "rar", "tar", "gz", "tgz", "bz2", "xz", "zst", "cab", "lz", "lzma", "jar", "war");
        Add(FileKind.DiskImage, "iso", "img", "dmg", "vhd", "vhdx", "vmdk", "vdi", "qcow2", "utm", "pvm", "ova", "ovf", "wim", "esd", "msi", "msix", "appx", "pkg", "ipsw", "avhdx");
        Add(FileKind.Document, "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "odt", "ods", "odp", "rtf", "txt", "csv", "md", "epub", "mobi", "psd", "ai", "indd", "sketch", "fig", "xd", "pages", "numbers", "key");
        return d;
    }

    public static FileKind Of(string path) => ByExt.TryGetValue(Path.GetExtension(path), out var k) ? k : FileKind.Other;

    public static string Title(this FileKind k) => k switch
    {
        FileKind.Video => "Video",
        FileKind.Image => "Images",
        FileKind.Archive => "Archives",
        FileKind.DiskImage => "Disk images",
        FileKind.Document => "Documents",
        _ => "Other",
    };
}

public sealed record LargeFileOptions
{
    /// <summary>Settings > Cleanup > Large file threshold.</summary>
    public long MinBytes { get; init; } = 50L * 1000 * 1000;
    /// <summary>False when NTFS last-access updates are off: the access time then says nothing.</summary>
    public bool TrustAccessTime { get; init; } = true;
}

/// <summary>
/// Large & Old Files (spec 6): big files in the user folder and when they were last opened.
/// Leaves out AppData, hidden and system folders, folders starting with a dot, links, and the
/// user's exclusions. Everything is the user's own data: Review risk, never pre-selected,
/// Recycle Bin only.
/// </summary>
public sealed class LargeFileScanner
{
    public const string ModuleId = "largeFiles";
    readonly PathEnvironment _env;
    readonly SafetyPolicy _policy;
    readonly AllocationEstimator _alloc;
    readonly Func<DateTime> _now;

    public LargeFileScanner(PathEnvironment env, SafetyPolicy policy, AllocationEstimator alloc, Func<DateTime>? now = null)
    {
        _env = env; _policy = policy; _alloc = alloc; _now = now ?? (() => DateTime.UtcNow);
    }

    /// <summary>True for folders the walk never enters.</summary>
    public bool SkipsFolder(string fullPath, in FsEntry e)
    {
        if (e.IsReparsePoint || e.IsHidden || e.IsSystem) return true;
        if (e.Name.StartsWith('.')) return true;
        if (PathUtil.PathEquals(fullPath, Path.Combine(_env.UserProfile, "AppData"))) return true;
        foreach (var ex in _policy.Exclusions) if (PathUtil.IsSameOrInside(fullPath, ex)) return true;
        return false;
    }

    public ScanResult Scan(LargeFileOptions options, IProgress<ScanProgress>? progress = null, CancellationToken ct = default)
    {
        var started = DateTimeOffset.Now;
        var items = new List<ScanItem>();
        var inaccessible = new List<string>();
        long bytes = 0;
        var lastReport = Environment.TickCount64;
        var stack = new Stack<string>();
        stack.Push(_env.UserProfile);
        while (stack.Count > 0)
        {
            ct.ThrowIfCancellationRequested();
            var dir = stack.Pop();
            List<FsEntry> entries;
            try { entries = FastDir.List(dir); }
            catch (Exception ex) when (ex is UnauthorizedAccessException or IOException or System.Security.SecurityException)
            {
                inaccessible.Add(dir);
                continue;
            }
            foreach (var e in entries)
            {
                var full = Path.Combine(dir, e.Name);
                if (e.IsDirectory)
                {
                    if (!SkipsFolder(full, e)) stack.Push(full);
                    continue;
                }
                if (e.Length < options.MinBytes) continue;
                var size = _alloc.Of(full, e);
                if (size < options.MinBytes && e.Length < options.MinBytes) continue;
                items.Add(MakeItem(full, e, size, options.TrustAccessTime));
                bytes += size;
            }
            if (progress != null && Environment.TickCount64 - lastReport > 100)
            {
                lastReport = Environment.TickCount64;
                progress.Report(new ScanProgress(dir, items.Count, bytes, null, "Walking folders"));
            }
        }
        items.Sort((a, b) => b.SizeBytes.CompareTo(a.SizeBytes));
        return new ScanResult(items, started, DateTimeOffset.Now, inaccessible);
    }

    ScanItem MakeItem(string path, in FsEntry e, long size, bool trustAccess)
    {
        var (lastUsed, opened) = LastUsed(e.ModifiedUtc, e.AccessedUtc, trustAccess);
        var kind = FileKinds.Of(path);
        return new ScanItem
        {
            Path = path,
            SizeBytes = size,
            ModuleId = ModuleId,
            CategoryId = kind.ToString(),
            Tag = kind.ToString(),
            Risk = Risk.Review,
            SelectedByDefault = false,
            Reason = Reason(lastUsed, opened, _now()),
            LastUsed = lastUsed == null ? null : new DateTimeOffset(lastUsed.Value, TimeSpan.Zero).ToLocalTime(),
            ModifiedAtScan = new DateTimeOffset(e.ModifiedUtc, TimeSpan.Zero),
            Mode = RemovalMode.Trash,
            Detail = _env.Pretty(Path.GetDirectoryName(path) ?? path),
        }.Normalized();
    }

    /// <summary>
    /// Last opened when the access time is trustworthy and clearly newer than the last write
    /// (NTFS often stops updating it); otherwise the last write, flagged as such.
    /// </summary>
    public static (DateTime? Date, bool Opened) LastUsed(DateTime modifiedUtc, DateTime accessedUtc, bool trustAccess)
    {
        bool validMod = modifiedUtc.Year > 1980;
        bool validAcc = accessedUtc.Year > 1980;
        if (trustAccess && validAcc && (!validMod || accessedUtc - modifiedUtc > TimeSpan.FromDays(1)))
            return (accessedUtc, true);
        return validMod ? (modifiedUtc, false) : (null, false);
    }

    /// <summary>"Not opened for 1 year", "Opened recently", "Not modified for 2 years (no open date)".</summary>
    public static string Reason(DateTime? lastUsedUtc, bool opened, DateTime nowUtc)
    {
        if (lastUsedUtc is not { } d) return "No date known";
        var days = (nowUtc - d).TotalDays;
        if (days < 30) return opened ? "Opened recently" : "Modified recently (no open date)";
        var span = Span(days);
        return opened ? $"Not opened for {span}" : $"Not modified for {span} (no open date)";
    }

    public static string Span(double days)
    {
        if (days < 365)
        {
            var m = Math.Max(1, (int)(days / 30.4));
            return m == 1 ? "1 month" : $"{m} months";
        }
        var y = (int)(days / 365.25);
        return y <= 1 ? "1 year" : $"{y} years";
    }
}
