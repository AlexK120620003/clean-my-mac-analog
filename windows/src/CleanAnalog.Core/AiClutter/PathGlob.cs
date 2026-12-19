using CleanAnalog.Core.Paths;

namespace CleanAnalog.Core.AiClutter;

/// <summary>Expands patterns with * and ? in any segment. Never follows reparse points.</summary>
public static class PathGlob
{
    public sealed record GlobMatch(string Path, bool IsDirectory);

    public static bool HasWildcard(string s) => s.Contains('*') || s.Contains('?');

    /// <summary>The fixed folder before the first wildcard segment; for a pattern without wildcards, its parent.</summary>
    public static string FixedPrefix(string pattern)
    {
        var segs = PathUtil.Normalize(pattern).Split('\\');
        int first = Array.FindIndex(segs, HasWildcard);
        if (first < 0) return Path.GetDirectoryName(PathUtil.Normalize(pattern)) ?? pattern;
        var prefix = string.Join('\\', segs.Take(first));
        return prefix.EndsWith(':') ? prefix + "\\" : prefix;
    }

    public static IEnumerable<GlobMatch> Expand(string pattern, ICollection<string>? inaccessible = null, CancellationToken ct = default)
    {
        var segs = PathUtil.Normalize(pattern).Split('\\');
        int first = Array.FindIndex(segs, HasWildcard);
        if (first < 0)
        {
            var p = string.Join('\\', segs);
            if (IsReparse(p)) yield break;
            if (Directory.Exists(p)) yield return new GlobMatch(p, true);
            else if (File.Exists(p)) yield return new GlobMatch(p, false);
            yield break;
        }
        var frontier = new List<string> { FixedPrefix(pattern) };
        for (int i = first; i < segs.Length; i++)
        {
            ct.ThrowIfCancellationRequested();
            bool last = i == segs.Length - 1;
            var seg = segs[i];
            var next = new List<string>();
            foreach (var dir in frontier)
            {
                if (!HasWildcard(seg))
                {
                    var child = Path.Combine(dir, seg);
                    if (IsReparse(child)) continue;
                    if (Directory.Exists(child) || (last && File.Exists(child))) next.Add(child);
                    continue;
                }
                List<FileSystemInfo> entries;
                try
                {
                    if (!Directory.Exists(dir)) continue;
                    entries = new DirectoryInfo(dir).EnumerateFileSystemInfos().ToList();
                }
                catch (Exception e) when (e is UnauthorizedAccessException or IOException) { inaccessible?.Add(dir); continue; }
                foreach (var e in entries)
                {
                    if ((e.Attributes & FileAttributes.ReparsePoint) != 0) continue;
                    if (!PathUtil.GlobMatch(e.Name, seg)) continue;
                    if (!last && e is not DirectoryInfo) continue;
                    next.Add(e.FullName);
                }
            }
            frontier = next;
        }
        foreach (var p in frontier)
        {
            FileAttributes a;
            try { a = File.GetAttributes(p); } catch { continue; }
            if ((a & FileAttributes.ReparsePoint) != 0) continue;
            yield return new GlobMatch(p, (a & FileAttributes.Directory) != 0);
        }
    }

    static bool IsReparse(string p)
    {
        try { return (File.GetAttributes(p) & FileAttributes.ReparsePoint) != 0; } catch { return false; }
    }
}
