using System.Security.Principal;
using CleanAnalog.Core.History;
using CleanAnalog.Core.Removal;
using CleanAnalog.Platform.FileSystem;

namespace CleanAnalog.Platform.History;

/// <summary>
/// Finds a recycled item by reading the $I records in X:\$Recycle.Bin\&lt;SID&gt; (read-only). The $I
/// file holds the original path and the deletion time; its $R twin holds the data.
/// </summary>
public sealed class WindowsRecycleBinLocator : IRecycleBinLocator
{
    readonly string _sid = WindowsIdentity.GetCurrent().User?.Value ?? "";
    /// <summary>How far the deletion time may be from the journal time.</summary>
    public TimeSpan Window { get; init; } = TimeSpan.FromMinutes(15);

    public RecycledEntry? Find(string originalPath, DateTimeOffset around)
    {
        try
        {
            var root = Path.GetPathRoot(originalPath);
            if (root == null || _sid.Length == 0) return null;
            var bin = Path.Combine(root, "$Recycle.Bin", _sid);
            if (!Directory.Exists(bin)) return null;
            string? best = null;
            var bestGap = TimeSpan.MaxValue;
            foreach (var info in Directory.EnumerateFiles(bin, "$I*"))
            {
                var rec = WindowsRecycleBin.ReadInfoFile(info);
                if (rec == null || !string.Equals(rec.Value.Path, originalPath, StringComparison.OrdinalIgnoreCase)) continue;
                var gap = (rec.Value.Deleted - around.UtcDateTime).Duration();
                if (gap > Window || gap >= bestGap) continue;
                best = info; bestGap = gap;
            }
            if (best == null) return null;
            var data = Path.Combine(bin, "$R" + Path.GetFileName(best)[2..]);
            if (!File.Exists(data) && !Directory.Exists(data)) return null;
            return new RecycledEntry(originalPath, data, best, around);
        }
        catch { return null; }
    }
}
