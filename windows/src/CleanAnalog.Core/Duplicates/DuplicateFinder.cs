using System.Buffers;
using System.Collections.Concurrent;
using System.IO.Hashing;
using CleanAnalog.Core.DiskMap;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Paths;

namespace CleanAnalog.Core.Duplicates;

/// <summary>A file the walk found, before any reading.</summary>
public sealed record DuplicateCandidate(string Path, long Length, long Allocated, DateTime ModifiedUtc);

/// <summary>One copy in a duplicate group.</summary>
public sealed record DuplicateFile(string Path, long Allocated, long Length, DateTime ModifiedUtc, bool InProject)
{
    public string Name => System.IO.Path.GetFileName(Path);
    public string Folder => System.IO.Path.GetDirectoryName(Path) ?? "";
}

/// <summary>Files with byte-identical contents.</summary>
public sealed record DuplicateGroup(string Id, long Length, IReadOnlyList<DuplicateFile> Files)
{
    /// <summary>Most common name among the copies (they can be named differently).</summary>
    public string DisplayName => Files.GroupBy(f => f.Name, StringComparer.OrdinalIgnoreCase)
        .OrderByDescending(g => g.Count()).ThenBy(g => DuplicateSelection.LooksLikeCopy(g.Key)).ThenBy(g => g.Key.Length)
        .ThenBy(g => g.Key, StringComparer.OrdinalIgnoreCase).First().Key;

    /// <summary>Space taken by all copies but one.</summary>
    public long WastedBytes => Files.Sum(f => f.Allocated) - Files.Max(f => f.Allocated);

    /// <summary>Every copy is inside a project folder (hidden by default).</summary>
    public bool OnlyInProjects => Files.All(f => f.InProject);
}

public sealed record DuplicateFinderResult(IReadOnlyList<DuplicateGroup> Groups, IReadOnlyList<string> Unreadable, int FilesOpened, long BytesHashed);

public sealed record DuplicateWalkOptions
{
    public long MinBytes { get; init; } = 100 * 1024;
    /// <summary>Only these extensions (Similar Photos); null = every file.</summary>
    public IReadOnlySet<string>? Extensions { get; init; }
}

/// <summary>
/// Collects candidate files for Duplicates and Similar Photos. Leaves out AppData, hidden and
/// dot folders, links, exclusions, and dependency/build folders where identical files are
/// there on purpose (removing a copy would break the project).
/// </summary>
public sealed class DuplicateWalker
{
    public static readonly IReadOnlySet<string> DependencyFolders = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
    {
        "node_modules", "bower_components", "Pods", "Carthage", "DerivedData", "site-packages", "venv", "__pycache__", "vendor",
        "obj", ".git", "$RECYCLE.BIN", "System Volume Information",
    };

    readonly PathEnvironment _env;
    readonly IReadOnlyList<string> _exclusions;
    readonly AllocationEstimator _alloc;

    public DuplicateWalker(PathEnvironment env, IReadOnlyList<string> exclusions, AllocationEstimator alloc)
    {
        _env = env; _exclusions = exclusions; _alloc = alloc;
    }

    public (List<DuplicateCandidate> Files, List<string> Inaccessible) Walk(string root, DuplicateWalkOptions options, IProgress<ScanProgress>? progress, CancellationToken ct)
    {
        var files = new List<DuplicateCandidate>();
        var inaccessible = new List<string>();
        var appData = Path.Combine(_env.UserProfile, "AppData");
        var stack = new Stack<string>();
        stack.Push(root.Length > 3 ? root.TrimEnd('\\') : root);
        long last = Environment.TickCount64;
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
                    if (e.IsReparsePoint || e.IsHidden || e.IsSystem || e.Name.StartsWith('.')) continue;
                    if (DependencyFolders.Contains(e.Name)) continue;
                    if (PathUtil.PathEquals(full, appData)) continue;
                    if (_exclusions.Any(x => PathUtil.IsSameOrInside(full, x))) continue;
                    stack.Push(full);
                    continue;
                }
                if (e.IsReparsePoint || e.Length < options.MinBytes) continue;
                if ((e.Attributes & (FileAttributes.Offline | (FileAttributes)0x00400000)) != 0) continue; // cloud-only placeholder
                if (options.Extensions != null && !options.Extensions.Contains(Path.GetExtension(e.Name))) continue;
                files.Add(new DuplicateCandidate(full, e.Length, _alloc.Of(full, e), e.ModifiedUtc));
            }
            if (progress != null && Environment.TickCount64 - last > 100)
            {
                last = Environment.TickCount64;
                progress.Report(new ScanProgress(dir, files.Count, 0, null, L.F("Walking folders, {0:N0} files so far", files.Count)));
            }
        }
        return (files, inaccessible);
    }
}

/// <summary>
/// Identical files, found in stages so most files are never read: (1) same length, hard links
/// of one file counted once; (2) hash of the first and last 16 KB; (3) full-content 128-bit
/// xxHash. Reading runs on a few threads with progress and cancel.
/// </summary>
public sealed class DuplicateFinder
{
    public const int Edge = 16 * 1024;
    readonly IFileIdentity _ids;
    readonly int _parallelism;

    public DuplicateFinder(IFileIdentity? ids = null, int parallelism = 4)
    {
        _ids = ids ?? new NoFileIdentity(); _parallelism = Math.Max(1, parallelism);
    }

    public DuplicateFinderResult Find(IReadOnlyList<DuplicateCandidate> candidates, Func<string, bool> inProject,
        IProgress<ScanProgress>? progress = null, CancellationToken ct = default)
    {
        var unreadable = new ConcurrentBag<string>();
        int opened = 0;
        long hashed = 0;

        // 1. Same length; hard links to one file count once.
        var bySize = candidates.GroupBy(c => c.Length).Where(g => g.Count() > 1).Select(g => DropHardLinks(g.ToList())).Where(g => g.Count > 1).ToList();
        progress?.Report(new ScanProgress(null, 0, 0, 0, L.F("Comparing {0:N0} files of equal size", bySize.Sum(g => g.Count))));

        // 2. First and last 16 KB.
        var partialWork = bySize.SelectMany(g => g).ToList();
        var partial = new ConcurrentDictionary<string, ulong>(StringComparer.OrdinalIgnoreCase);
        long totalPartial = partialWork.Count;
        long donePartial = 0;
        Parallel.ForEach(partialWork, new ParallelOptions { MaxDegreeOfParallelism = _parallelism, CancellationToken = ct }, c =>
        {
            try
            {
                long local = 0;
                partial[c.Path] = c.Length <= 2 * Edge ? Full(c.Path, ref local).Item1 : EdgesHash(c.Path, c.Length);
                Interlocked.Add(ref hashed, local);
                Interlocked.Increment(ref opened);
            }
            catch { unreadable.Add(c.Path); }
            var d = Interlocked.Increment(ref donePartial);
            if (d % 64 == 0) progress?.Report(new ScanProgress(c.Path, 0, 0, 0.3 * d / Math.Max(1, totalPartial), L.T("Comparing")));
        });

        var stage2 = bySize.SelectMany(g => g.Where(c => partial.ContainsKey(c.Path)).GroupBy(c => (c.Length, partial[c.Path])))
            .Where(g => g.Count() > 1).Select(g => g.ToList()).ToList();

        // 3. Whole files (small ones were already hashed whole).
        var fullHash = new ConcurrentDictionary<string, UInt128>(StringComparer.OrdinalIgnoreCase);
        var fullWork = stage2.SelectMany(g => g).Where(c => c.Length > 2 * Edge).ToList();
        long totalBytes = Math.Max(1, fullWork.Sum(c => c.Length));
        long doneBytes = 0;
        Parallel.ForEach(fullWork, new ParallelOptions { MaxDegreeOfParallelism = _parallelism, CancellationToken = ct }, c =>
        {
            try
            {
                long local = 0;
                fullHash[c.Path] = Full(c.Path, ref local).Item2;
                Interlocked.Add(ref hashed, local);
            }
            catch { unreadable.Add(c.Path); }
            var d = Interlocked.Add(ref doneBytes, c.Length);
            progress?.Report(new ScanProgress(c.Path, 0, 0, 0.3 + 0.7 * d / totalBytes, L.T("Hashing")));
        });
        ct.ThrowIfCancellationRequested();

        var groups = new List<DuplicateGroup>();
        foreach (var g in stage2)
        {
            IEnumerable<IGrouping<UInt128, DuplicateCandidate>> sub = g[0].Length <= 2 * Edge
                ? g.GroupBy(c => (UInt128)partial[c.Path])
                : g.Where(c => fullHash.ContainsKey(c.Path)).GroupBy(c => fullHash[c.Path]);
            foreach (var s in sub)
            {
                var list = s.ToList();
                if (list.Count < 2) continue;
                var files = list.Select(c => new DuplicateFile(c.Path, c.Allocated, c.Length, c.ModifiedUtc, inProject(c.Path)))
                    .OrderBy(f => f.Path, StringComparer.OrdinalIgnoreCase).ToList();
                groups.Add(new DuplicateGroup($"{s.Key:x32}-{list[0].Length}", list[0].Length, files));
            }
        }
        groups.Sort((a, b) => b.WastedBytes.CompareTo(a.WastedBytes));
        return new DuplicateFinderResult(groups, unreadable.ToList(), opened, hashed);
    }

    List<DuplicateCandidate> DropHardLinks(List<DuplicateCandidate> group)
    {
        var seen = new HashSet<(ulong, ulong)>();
        var keep = new List<DuplicateCandidate>();
        foreach (var c in group)
        {
            if (_ids.Get(c.Path) is { Links: > 1 } id && !seen.Add((id.Volume, id.Index))) continue;
            keep.Add(c);
        }
        return keep;
    }

    static FileStream Open(string path) =>
        new(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 1, FileOptions.SequentialScan);

    /// <summary>xxHash64 of the first and last 16 KB, seeded with the length.</summary>
    public static ulong EdgesHash(string path, long length)
    {
        using var fs = Open(path);
        var buf = ArrayPool<byte>.Shared.Rent(2 * Edge);
        try
        {
            int n = ReadFull(fs, buf, 0, Edge);
            fs.Seek(Math.Max(Edge, length - Edge), SeekOrigin.Begin);
            n += ReadFull(fs, buf, n, Edge);
            return XxHash64.HashToUInt64(buf.AsSpan(0, n), length);
        }
        finally { ArrayPool<byte>.Shared.Return(buf); }
    }

    /// <summary>Whole-file hash: 64-bit (for the partial stage of small files) and 128-bit.</summary>
    public static (ulong, UInt128) Full(string path, ref long bytes)
    {
        using var fs = Open(path);
        var h64 = new XxHash64(fs.Length);
        var h128 = new XxHash128();
        var buf = ArrayPool<byte>.Shared.Rent(1 << 20);
        try
        {
            int n;
            while ((n = fs.Read(buf, 0, 1 << 20)) > 0)
            {
                h64.Append(buf.AsSpan(0, n));
                h128.Append(buf.AsSpan(0, n));
                bytes += n;
            }
        }
        finally { ArrayPool<byte>.Shared.Return(buf); }
        return (h64.GetCurrentHashAsUInt64(), h128.GetCurrentHashAsUInt128());
    }

    static int ReadFull(Stream s, byte[] buf, int offset, int count)
    {
        int total = 0;
        while (total < count)
        {
            int n = s.Read(buf, offset + total, count - total);
            if (n <= 0) break;
            total += n;
        }
        return total;
    }
}

/// <summary>
/// Whether a file sits inside a project: a parent folder (up to the home folder) holds .git,
/// .hg, .svn or PG_VERSION (a PostgreSQL data folder). Cached per folder.
/// </summary>
public sealed class ProjectDetector
{
    readonly string _stop;
    readonly ConcurrentDictionary<string, bool> _cache = new(StringComparer.OrdinalIgnoreCase);
    static readonly string[] Markers = [".git", ".hg", ".svn", "PG_VERSION"];

    public ProjectDetector(string home) { _stop = PathUtil.Normalize(home); }

    public bool IsInProject(string filePath) => FolderInProject(Path.GetDirectoryName(filePath));

    bool FolderInProject(string? dir)
    {
        if (string.IsNullOrEmpty(dir) || PathUtil.PathEquals(dir, _stop) || PathUtil.IsDriveRoot(dir)) return false;
        if (_cache.TryGetValue(dir, out var hit)) return hit;
        bool here = Markers.Any(m => Path.Exists(Path.Combine(dir, m)));
        var result = here || FolderInProject(Path.GetDirectoryName(dir));
        _cache[dir] = result;
        return result;
    }
}
