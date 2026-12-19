namespace CleanAnalog.Core.Paths;

public static class PathUtil
{
    static readonly StringComparison Cmp = StringComparison.OrdinalIgnoreCase;

    /// <summary>Normalizes separators and trailing slashes. Does not resolve "..".</summary>
    public static string Normalize(string path)
    {
        var p = path.Replace('/', '\\');
        if (p.Length > 3) p = p.TrimEnd('\\');
        return p;
    }

    /// <summary>True for an absolute, fully qualified path with no "." or ".." segments.</summary>
    public static bool IsCleanAbsolute(string path)
    {
        if (string.IsNullOrWhiteSpace(path)) return false;
        if (!Path.IsPathFullyQualified(path)) return false;
        var segs = Normalize(path).Split('\\', StringSplitOptions.RemoveEmptyEntries);
        foreach (var s in segs)
        {
            if (s == "." || s == "..") return false;
        }
        return true;
    }

    /// <summary>True when <paramref name="path"/> is strictly inside <paramref name="root"/> (not equal).</summary>
    public static bool IsStrictlyInside(string path, string root)
    {
        var p = Normalize(path);
        var r = Normalize(root);
        if (p.Length <= r.Length) return false;
        if (!p.StartsWith(r, Cmp)) return false;
        return r.EndsWith('\\') || p[r.Length] == '\\';
    }

    /// <summary>True when <paramref name="path"/> equals <paramref name="root"/> or is inside it.</summary>
    public static bool IsSameOrInside(string path, string root) =>
        string.Equals(Normalize(path), Normalize(root), Cmp) || IsStrictlyInside(path, root);

    public static bool PathEquals(string a, string b) => string.Equals(Normalize(a), Normalize(b), Cmp);

    /// <summary>True for "C:\" style drive roots and UNC share roots.</summary>
    public static bool IsDriveRoot(string path)
    {
        var p = Normalize(path);
        if (p.Length <= 3 && p.Length >= 2 && p[1] == ':') return true;
        var root = Path.GetPathRoot(p);
        return root != null && PathEquals(root, p);
    }

    /// <summary>Simple glob for one path segment: * and ? wildcards, case-insensitive.</summary>
    public static bool GlobMatch(string name, string pattern)
    {
        return Match(name.AsSpan(), pattern.AsSpan());

        static bool Match(ReadOnlySpan<char> s, ReadOnlySpan<char> p)
        {
            int si = 0, pi = 0, star = -1, mark = 0;
            while (si < s.Length)
            {
                if (pi < p.Length && (p[pi] == '?' || char.ToLowerInvariant(p[pi]) == char.ToLowerInvariant(s[si])))
                {
                    si++; pi++;
                }
                else if (pi < p.Length && p[pi] == '*')
                {
                    star = pi++; mark = si;
                }
                else if (star >= 0)
                {
                    pi = star + 1; si = ++mark;
                }
                else return false;
            }
            while (pi < p.Length && p[pi] == '*') pi++;
            return pi == p.Length;
        }
    }
}
