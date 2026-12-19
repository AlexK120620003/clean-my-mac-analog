using System.Text;
using CleanAnalog.Core.Localization;

namespace CleanAnalog.Core.DiskMap;

public enum DiskNodeKind
{
    Directory = 0,
    File = 1,
    /// <summary>Files under the small-file limit in one folder, merged into one block.</summary>
    SmallFiles = 2,
    /// <summary>A folder that could not be read. Shown hatched, never as empty.</summary>
    NoAccess = 3,
}

/// <summary>One block of the Space Map: a folder, a big file, merged small files or a no-access folder.</summary>
public sealed class DiskNode
{
    List<DiskNode>? _children;

    public DiskNode(string name, DiskNodeKind kind, long size = 0, int files = 0, DateTime modifiedUtc = default)
    {
        Name = name; Kind = kind; Size = size; Files = files; ModifiedUtc = modifiedUtc;
    }

    /// <summary>File or folder name. The root holds its full path.</summary>
    public string Name { get; }
    public DiskNodeKind Kind { get; internal set; }
    /// <summary>Bytes on disk (folders: everything inside).</summary>
    public long Size { get; internal set; }
    /// <summary>Number of files inside (merged block: how many were merged).</summary>
    public int Files { get; internal set; }
    public DateTime ModifiedUtc { get; internal set; }
    public DiskNode? Parent { get; internal set; }
    public IReadOnlyList<DiskNode> Children => (IReadOnlyList<DiskNode>?)_children ?? [];
    public bool HasChildren => _children is { Count: > 0 };
    public bool IsRoot => Parent == null;

    /// <summary>Real path on disk; merged blocks point at their folder.</summary>
    public string FullPath
    {
        get
        {
            if (Parent == null) return Name;
            if (Kind == DiskNodeKind.SmallFiles) return Parent.FullPath;
            var parent = Parent.FullPath;
            return parent.EndsWith('\\') ? parent + Name : parent + "\\" + Name;
        }
    }

    /// <summary>Shown on the block: "1,204 smaller files" for a merged block.</summary>
    public string DisplayName => Kind == DiskNodeKind.SmallFiles ? L.Count(Files, "smaller file") : Parent == null ? Name : Name;

    public bool CanOpen => Kind == DiskNodeKind.Directory && HasChildren;

    internal void Add(DiskNode child)
    {
        child.Parent = this;
        (_children ??= []).Add(child);
    }

    /// <summary>
    /// A throwaway root for drawing while a scan runs: holds the finished top-level folders
    /// without taking them over (their parent stays the real root).
    /// </summary>
    public static DiskNode Preview(string rootPath, IEnumerable<DiskNode> ready)
    {
        var root = new DiskNode(rootPath, DiskNodeKind.Directory);
        root._children = ready.OrderByDescending(n => n.Size).ToList();
        root.Size = root._children.Sum(n => n.Size);
        root.Files = root._children.Sum(n => n.Files);
        return root;
    }

    internal void SortBySize() => _children?.Sort((a, b) => b.Size.CompareTo(a.Size));

    /// <summary>Removes a block after it went to the Recycle Bin, without a rescan: sizes above it shrink.</summary>
    public bool Detach()
    {
        if (Parent?._children == null || !Parent._children.Remove(this)) return false;
        // Ancestors shrink, so keep each level ordered largest first, as after a scan.
        for (var p = Parent; p != null; p = p.Parent) { p.Size -= Size; p.Files -= Files; p.Parent?.SortBySize(); }
        Parent = null;
        return true;
    }

    /// <summary>Finds a node by full path (case-insensitive), or null.</summary>
    public DiskNode? Find(string path)
    {
        var mine = FullPath.TrimEnd('\\');
        var target = path.TrimEnd('\\');
        if (string.Equals(mine, target, StringComparison.OrdinalIgnoreCase)) return this;
        if (!target.StartsWith(mine + "\\", StringComparison.OrdinalIgnoreCase)) return null;
        DiskNode? node = this;
        foreach (var seg in target[(mine.Length + 1)..].Split('\\', StringSplitOptions.RemoveEmptyEntries))
        {
            node = node.Children.FirstOrDefault(c => c.Kind != DiskNodeKind.SmallFiles && string.Equals(c.Name, seg, StringComparison.OrdinalIgnoreCase));
            if (node == null) return null;
        }
        return node;
    }

    /// <summary>Chain from the root down to this node (for breadcrumbs).</summary>
    public IReadOnlyList<DiskNode> Lineage()
    {
        var list = new List<DiskNode>();
        for (var n = this; n != null; n = n.Parent) list.Add(n);
        list.Reverse();
        return list;
    }

    /// <summary>What the tooltip says about the block's kind.</summary>
    public string KindText => Kind switch
    {
        DiskNodeKind.SmallFiles => L.T("Files under 512 KB, merged into one block"),
        DiskNodeKind.NoAccess => L.T("No access. Run as administrator to see inside"),
        DiskNodeKind.File => L.T("File"),
        _ => L.F("Folder, {0}", L.Count(Files, "file")),
    };
}

/// <summary>A finished (or cached) walk.</summary>
public sealed class DiskTree
{
    public DiskTree(DiskNode root, DateTimeOffset scanned, IReadOnlyList<string> inaccessible)
    {
        Root = root; Scanned = scanned; Inaccessible = inaccessible;
    }

    public DiskNode Root { get; }
    public string RootPath => Root.Name;
    public DateTimeOffset Scanned { get; }
    public IReadOnlyList<string> Inaccessible { get; }
    public long TotalSize => Root.Size;

    // ----- cache: a compact binary file so the map shows again after a restart -----

    const int Magic = 0x43414D31; // "CAM1"

    public void Save(string file, long minBytes = 0)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(file)!);
        var tmp = file + ".tmp";
        using (var fs = new FileStream(tmp, FileMode.Create, FileAccess.Write))
        using (var w = new BinaryWriter(fs, Encoding.UTF8))
        {
            w.Write(Magic);
            w.Write(Scanned.ToUnixTimeSeconds());
            w.Write(Inaccessible.Count);
            foreach (var i in Inaccessible) w.Write(i);
            Write(w, Root, minBytes);
        }
        File.Move(tmp, file, true);
    }

    static void Write(BinaryWriter w, DiskNode n, long minBytes)
    {
        w.Write(n.Name);
        w.Write((byte)n.Kind);
        w.Write(n.Size);
        w.Write(n.Files);
        w.Write(n.ModifiedUtc.Ticks);
        var kids = n.Children.Where(c => c.Size >= minBytes || c.Kind == DiskNodeKind.NoAccess).ToList();
        w.Write(kids.Count);
        foreach (var c in kids) Write(w, c, minBytes);
    }

    public static DiskTree? Load(string file)
    {
        try
        {
            if (!File.Exists(file)) return null;
            using var fs = File.OpenRead(file);
            using var r = new BinaryReader(fs, Encoding.UTF8);
            if (r.ReadInt32() != Magic) return null;
            var scanned = DateTimeOffset.FromUnixTimeSeconds(r.ReadInt64()).ToLocalTime();
            var n = r.ReadInt32();
            var inacc = new List<string>(n);
            for (int i = 0; i < n; i++) inacc.Add(r.ReadString());
            var root = Read(r);
            return new DiskTree(root, scanned, inacc);
        }
        catch { return null; }
    }

    static DiskNode Read(BinaryReader r)
    {
        var node = new DiskNode(r.ReadString(), (DiskNodeKind)r.ReadByte(), r.ReadInt64(), r.ReadInt32(), new DateTime(r.ReadInt64(), DateTimeKind.Utc));
        var count = r.ReadInt32();
        for (int i = 0; i < count; i++) node.Add(Read(r));
        return node;
    }
}
