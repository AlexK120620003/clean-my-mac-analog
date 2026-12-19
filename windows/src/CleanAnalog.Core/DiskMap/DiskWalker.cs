using System.Collections.Concurrent;
using System.Diagnostics;

namespace CleanAnalog.Core.DiskMap;

public sealed record DiskWalkOptions
{
    /// <summary>Files smaller than this are merged into one "N smaller files" block per folder.</summary>
    public long SmallFileLimit { get; init; } = 512 * 1024;
    /// <summary>Folders to leave out entirely (exclusions, nested roots), by full path.</summary>
    public Func<string, bool>? SkipDirectory { get; init; }
    /// <summary>Hard links are checked for files at least this big (opening every tiny file is slow).</summary>
    public long HardLinkCheckMin { get; init; } = 64 * 1024;
    /// <summary>When set, files created after this moment are collected for Disk History's backfill.</summary>
    public DateTime? BornAfterUtc { get; init; }
    /// <summary>Expected total, for a determinate progress bar (previous scan or used space).</summary>
    public long? ExpectedBytes { get; init; }
    public int Parallelism { get; init; } = 4;
}

public sealed record DiskWalkProgress(string CurrentPath, long Bytes, int Files, double? Fraction, IReadOnlyList<DiskNode>? Ready);

/// <summary>A file that exists now and appeared after the backfill start (or a folder's worth of them on one day).</summary>
public sealed record BornFile(string Path, long Bytes, DateTime CreatedUtc);

public sealed record DiskWalkResult(DiskTree Tree, IReadOnlyList<BornFile> Born);

/// <summary>
/// Walks a folder or a whole drive for the Space Map and Disk History. Never follows reparse
/// points (junctions, symlinks, mount points), so it stays on the volume and never enters a
/// folder twice; hard links are counted once; unreadable folders become "No access" blocks.
/// Top-level folders are walked in parallel and handed out as soon as each is done.
/// </summary>
public sealed class DiskWalker
{
    readonly AllocationEstimator _alloc;
    readonly IFileIdentity _ids;

    public DiskWalker(AllocationEstimator alloc, IFileIdentity? ids = null)
    {
        _alloc = alloc; _ids = ids ?? new NoFileIdentity();
    }

    sealed class State
    {
        public required DiskWalkOptions Options;
        public required CancellationToken Ct;
        public IProgress<DiskWalkProgress>? Progress;
        public readonly ConcurrentDictionary<(ulong, ulong), byte> SeenLinks = new();
        public readonly ConcurrentBag<string> Inaccessible = [];
        public readonly ConcurrentDictionary<(string Dir, DateTime Day), (long Bytes, DateTime Created)> BornBuckets = new();
        public readonly ConcurrentBag<BornFile> BornBig = [];
        public long Bytes;
        public int Files;
        public readonly Stopwatch Clock = Stopwatch.StartNew();
        public long LastReport;
        public DiskNode? Root;
        public readonly object RootLock = new();
    }

    public DiskWalkResult Walk(string rootPath, DiskWalkOptions? options = null, IProgress<DiskWalkProgress>? progress = null, CancellationToken ct = default)
    {
        options ??= new DiskWalkOptions();
        var root = rootPath.Length > 3 ? rootPath.TrimEnd('\\') : rootPath;
        var st = new State { Options = options, Ct = ct, Progress = progress };
        var rootNode = new DiskNode(root, DiskNodeKind.Directory);
        st.Root = rootNode;

        List<FsEntry> entries;
        try { entries = FastDir.List(root); }
        catch (Exception ex) when (ex is UnauthorizedAccessException or IOException or System.Security.SecurityException)
        {
            rootNode.Kind = DiskNodeKind.NoAccess;
            return new DiskWalkResult(new DiskTree(rootNode, DateTimeOffset.Now, [root]), []);
        }

        var subdirs = new List<string>();
        AddFiles(rootNode, root, entries, st, subdirs);

        // Top-level folders in parallel; each finished subtree joins the root right away.
        Parallel.ForEach(subdirs, new ParallelOptions { MaxDegreeOfParallelism = Math.Max(1, options.Parallelism), CancellationToken = ct }, sub =>
        {
            var node = WalkDir(Path.Combine(root, sub), sub, st);
            if (node == null) return;
            lock (st.RootLock)
            {
                rootNode.Add(node);
                rootNode.Size += node.Size;
                rootNode.Files += node.Files;
                Report(st, Path.Combine(root, sub), force: true);
            }
        });
        ct.ThrowIfCancellationRequested();
        rootNode.SortBySize();

        var born = st.BornBig.ToList();
        foreach (var ((dir, _), (bytes, created)) in st.BornBuckets) born.Add(new BornFile(dir + "\\*", bytes, created));
        var inacc = st.Inaccessible.Distinct(StringComparer.OrdinalIgnoreCase).OrderBy(p => p, StringComparer.OrdinalIgnoreCase).ToList();
        return new DiskWalkResult(new DiskTree(rootNode, DateTimeOffset.Now, inacc), born);
    }

    DiskNode? WalkDir(string path, string name, State st)
    {
        st.Ct.ThrowIfCancellationRequested();
        if (st.Options.SkipDirectory?.Invoke(path) == true) return null;
        var node = new DiskNode(name, DiskNodeKind.Directory);
        List<FsEntry> entries;
        try { entries = FastDir.List(path); }
        catch (Exception ex) when (ex is UnauthorizedAccessException or IOException or System.Security.SecurityException)
        {
            node.Kind = DiskNodeKind.NoAccess;
            st.Inaccessible.Add(path);
            return node;
        }
        var subdirs = new List<string>();
        AddFiles(node, path, entries, st, subdirs);
        foreach (var sub in subdirs)
        {
            var child = WalkDir(Path.Combine(path, sub), sub, st);
            if (child == null) continue;
            node.Add(child);
            node.Size += child.Size;
            node.Files += child.Files;
        }
        node.SortBySize();
        Report(st, path, force: false);
        return node;
    }

    void AddFiles(DiskNode node, string dirPath, List<FsEntry> entries, State st, List<string> subdirs)
    {
        long small = 0; int smallCount = 0; var smallNewest = DateTime.MinValue;
        var opt = st.Options;
        foreach (var e in entries)
        {
            if (e.IsDirectory)
            {
                // Junctions, symlinks and mount points are never entered.
                if (!e.IsReparsePoint) subdirs.Add(e.Name);
                continue;
            }
            var full = Path.Combine(dirPath, e.Name);
            long bytes = _alloc.Of(full, e);
            if (bytes >= opt.HardLinkCheckMin && _ids.Get(full) is { Links: > 1 } id && !st.SeenLinks.TryAdd((id.Volume, id.Index), 0))
                bytes = 0; // another link to the same data was counted already
            Interlocked.Add(ref st.Bytes, bytes);
            Interlocked.Increment(ref st.Files);
            if (opt.BornAfterUtc is { } after && e.CreatedUtc >= after && bytes > 0) NoteBorn(st, dirPath, full, bytes, e.CreatedUtc);

            if (e.Length < opt.SmallFileLimit)
            {
                small += bytes; smallCount++;
                if (e.ModifiedUtc > smallNewest) smallNewest = e.ModifiedUtc;
            }
            else
            {
                node.Add(new DiskNode(e.Name, DiskNodeKind.File, bytes, 1, e.ModifiedUtc));
                node.Size += bytes;
                node.Files++;
            }
        }
        if (smallCount > 0)
        {
            node.Add(new DiskNode("", DiskNodeKind.SmallFiles, small, smallCount, smallNewest));
            node.Size += small;
            node.Files += smallCount;
        }
    }

    static void NoteBorn(State st, string dir, string full, long bytes, DateTime createdUtc)
    {
        if (bytes >= 100_000_000) { st.BornBig.Add(new BornFile(full, bytes, createdUtc)); return; }
        var day = createdUtc.ToLocalTime().Date;
        st.BornBuckets.AddOrUpdate((dir, day), (bytes, createdUtc),
            (_, old) => (old.Bytes + bytes, createdUtc > old.Created ? createdUtc : old.Created));
    }

    static void Report(State st, string path, bool force)
    {
        if (st.Progress == null) return;
        var now = st.Clock.ElapsedMilliseconds;
        var last = Interlocked.Read(ref st.LastReport);
        if (!force && now - last < 120) return;
        if (Interlocked.CompareExchange(ref st.LastReport, now, last) != last && !force) return;
        var bytes = Interlocked.Read(ref st.Bytes);
        double? fraction = st.Options.ExpectedBytes is > 0 and var exp ? Math.Min(0.99, bytes / (double)exp) : null;
        IReadOnlyList<DiskNode>? ready = null;
        if (force && st.Root != null) ready = st.Root.Children.ToList();
        st.Progress.Report(new DiskWalkProgress(path, bytes, st.Files, fraction, ready));
    }
}
