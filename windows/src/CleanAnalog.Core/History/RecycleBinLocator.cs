using CleanAnalog.Core.Journal;
using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Removal;
using CleanAnalog.Core.Safety;

namespace CleanAnalog.Core.History;

/// <summary>Finds an item in the Recycle Bin by the path it had before it was recycled (History Undo).</summary>
public interface IRecycleBinLocator
{
    /// <summary>The newest bin entry for <paramref name="originalPath"/> deleted near <paramref name="around"/>, or null.</summary>
    RecycledEntry? Find(string originalPath, DateTimeOffset around);
}

/// <summary>
/// Locator for <see cref="FolderRecycleBin"/> (demo mode and tests): entries are named "&lt;id&gt;_&lt;name&gt;",
/// and the bin's index says which path each came from, so several "Cache" folders each go back to
/// their own place. Entries the index does not know (bins from older builds) match by name.
/// </summary>
public sealed class FolderRecycleBinLocator(string binFolder) : IRecycleBinLocator
{
    public RecycledEntry? Find(string originalPath, DateTimeOffset around)
    {
        try
        {
            if (!Directory.Exists(binFolder)) return null;
            var wanted = originalPath.TrimEnd('\\', '/');
            var name = Path.GetFileName(wanted);
            var index = FolderRecycleBin.ReadIndex(binFolder);
            bool Matches(string p)
            {
                var n = Path.GetFileName(p);
                if (index.TryGetValue(n, out var from)) return PathUtil.PathEquals(from.TrimEnd('\\', '/'), wanted);
                int u = n.IndexOf('_');
                return u > 0 && string.Equals(n[(u + 1)..], name, StringComparison.OrdinalIgnoreCase);
            }
            var match = Directory.EnumerateFileSystemEntries(binFolder)
                .Where(Matches)
                // Recorded entries first: a by-name guess only when nothing recorded fits.
                .OrderByDescending(p => index.ContainsKey(Path.GetFileName(p)))
                .ThenByDescending(p => File.GetLastAccessTimeUtc(p))
                .FirstOrDefault();
            return match == null ? null : new RecycledEntry(originalPath, match, null, around);
        }
        catch { return null; }
    }
}

public sealed record HistoryUndoPlan(IReadOnlyList<RecycledEntry> Found, IReadOnlyList<string> Missing);

public static class HistoryUndo
{
    /// <summary>Which paths of a record are still in the bin.</summary>
    public static HistoryUndoPlan Plan(OperationRecord record, IRecycleBinLocator locator)
    {
        var found = new List<RecycledEntry>();
        var missing = new List<string>();
        foreach (var p in record.Paths)
        {
            if (File.Exists(p) || Directory.Exists(p)) { missing.Add(p); continue; } // the place is taken again
            var e = locator.Find(p, record.Date);
            if (e != null) found.Add(e); else missing.Add(p);
        }
        return new HistoryUndoPlan(found, missing);
    }

    /// <summary>
    /// A report SafeRemover.Undo accepts. The module's original scope is not in the journal, so the
    /// restore scope is each item's own parent folder: the blacklist, exclusions and other users'
    /// profiles still apply, because SafeRemover checks every path against the policy.
    /// </summary>
    public static RemoveReport ReportFor(OperationRecord record, IReadOnlyList<RecycledEntry> entries) => new()
    {
        ModuleId = record.Module,
        DryRun = false,
        Trashed = entries,
        PermanentCount = 0,
        Scope = new RemovalScope
        {
            AllowedRoots = entries.Select(e => Path.GetDirectoryName(e.OriginalPath)!).Where(d => d != null).Distinct(StringComparer.OrdinalIgnoreCase).ToList(),
            AllowsUserData = true,
        },
    };
}
