using CleanAnalog.Core.DiskMap;
using CleanAnalog.Core.Drives;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Localization;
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
    public bool SkipsFolder(string fullPath, in FsEntry e) => SkipsFolder(fullPath, e, null);

    /// <summary>As above; "Games" right in <paramref name="driveRoot"/> also counts as a game library.</summary>
    public bool SkipsFolder(string fullPath, in FsEntry e, string? driveRoot)
    {
        if (e.IsReparsePoint || e.IsHidden || e.IsSystem) return true;
        if (e.Name.StartsWith('.')) return true;
        if (PathUtil.PathEquals(fullPath, Path.Combine(_env.UserProfile, "AppData"))) return true;
        // Game libraries (Games, SteamLibrary, Epic Games…) hold launcher-managed game data, not old files.
        if (GameLibraries.IsGameFolder(fullPath, _env.UserProfile, driveRoot)) return true;
        foreach (var ex in _policy.Exclusions) if (PathUtil.IsSameOrInside(fullPath, ex)) return true;
        return false;
    }

    /// <summary>The user folder, plus known folders moved out of it (Documents on D:, say).</summary>
    public ScanResult Scan(LargeFileOptions options, IProgress<ScanProgress>? progress = null, CancellationToken ct = default)
    {
        var starts = new List<(string Dir, string? Root)> { (_env.UserProfile, null) };
        starts.AddRange(DriveFolders.MovedKnownFolders(_env).Where(Directory.Exists).Select(p => (p, (string?)null)));
        return Walk(starts, null, options, progress, ct);
    }

    /// <summary>
    /// The user's folders on another drive: each of <paramref name="roots"/> (from
    /// <see cref="DriveFolders.ScanRoots"/>) and big files straight in the drive root. Items carry
    /// their top folder as <see cref="ScanItem.Root"/>; files in the drive root have none, so the
    /// policy keeps them.
    /// </summary>
    public ScanResult ScanDrive(DriveEntry drive, IReadOnlyList<string> roots, LargeFileOptions options, IProgress<ScanProgress>? progress = null, CancellationToken ct = default)
    {
        var started = DateTimeOffset.Now;
        var loose = new List<ScanItem>();
        try
        {
            foreach (var e in FastDir.List(drive.Root))
            {
                if (e.IsDirectory || e.IsHidden || e.IsSystem || e.IsReparsePoint || DriveFolders.IsSkippedRootFile(e.Name) || e.Length < options.MinBytes) continue;
                var full = Path.Combine(drive.Root, e.Name);
                loose.Add(MakeItem(full, e, _alloc.Of(full, e), options.TrustAccessTime, drive, null));
            }
        }
        catch (Exception ex) when (ex is UnauthorizedAccessException or IOException or System.Security.SecurityException) { }
        // Game libraries (D:\Games, D:\SteamLibrary…) hold launcher-managed game data, not old files.
        var searched = roots.Where(x => !GameLibraries.IsGameFolder(x, drive.Root, _env.UserProfile)).Select(x => (x, (string?)x)).ToList();
        var r = Walk(searched, drive, options, progress, ct);
        var items = r.Items.Concat(loose).OrderByDescending(i => i.SizeBytes).ToList();
        return new ScanResult(items, started, DateTimeOffset.Now, r.Inaccessible);
    }

    ScanResult Walk(List<(string Dir, string? Root)> starts, DriveEntry? drive, LargeFileOptions options, IProgress<ScanProgress>? progress, CancellationToken ct)
    {
        var started = DateTimeOffset.Now;
        var items = new List<ScanItem>();
        var inaccessible = new List<string>();
        long bytes = 0;
        var lastReport = Environment.TickCount64;
        var stack = new Stack<(string Dir, string? Root)>();
        foreach (var s in Enumerable.Reverse(starts)) stack.Push(s);
        while (stack.Count > 0)
        {
            ct.ThrowIfCancellationRequested();
            var (dir, root) = stack.Pop();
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
                    if (!SkipsFolder(full, e, drive?.Root)) stack.Push((full, root));
                    continue;
                }
                if (e.Length < options.MinBytes) continue;
                var size = _alloc.Of(full, e);
                if (size < options.MinBytes && e.Length < options.MinBytes) continue;
                items.Add(MakeItem(full, e, size, options.TrustAccessTime, drive, root));
                bytes += size;
            }
            if (progress != null && Environment.TickCount64 - lastReport > 100)
            {
                lastReport = Environment.TickCount64;
                progress.Report(new ScanProgress(dir, items.Count, bytes, null, L.T("Walking folders")));
            }
        }
        items.Sort((a, b) => b.SizeBytes.CompareTo(a.SizeBytes));
        return new ScanResult(items, started, DateTimeOffset.Now, inaccessible);
    }

    ScanItem MakeItem(string path, in FsEntry e, long size, bool trustAccess, DriveEntry? drive, string? root)
    {
        var dir = Path.GetDirectoryName(path) ?? path;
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
            Detail = drive != null ? drive.Display(dir) : _env.Pretty(dir),
            Root = root,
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
        if (lastUsedUtc is not { } d) return L.T("No date known");
        var days = (nowUtc - d).TotalDays;
        if (days < 30) return opened ? L.T("Opened recently") : L.T("Modified recently (no open date)");
        var span = Span(days);
        return opened ? L.F("Not opened for {0}", span) : L.F("Not modified for {0} (no open date)", span);
    }

    public static string Span(double days)
    {
        if (days < 365)
        {
            var m = Math.Max(1, (int)(days / 30.4));
            return Fmt.Count(m, "month");
        }
        var y = (int)(days / 365.25);
        return Fmt.Count(Math.Max(1, y), "year");
    }
}
