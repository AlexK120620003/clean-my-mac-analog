using CleanAnalog.Core.Models;
using CleanAnalog.Core.Paths;

namespace CleanAnalog.Core.Duplicates;

public enum KeepRuleKind { Smart, Newest, Oldest, InFolder }

/// <summary>Which copy of a duplicate group to keep (spec 7.2, "Auto-select").</summary>
public sealed record KeepRule(KeepRuleKind Kind, string? Folder = null)
{
    public static readonly KeepRule Smart = new(KeepRuleKind.Smart);
    public static readonly KeepRule Newest = new(KeepRuleKind.Newest);
    public static readonly KeepRule Oldest = new(KeepRuleKind.Oldest);
    public static KeepRule InFolder(string folder) => new(KeepRuleKind.InFolder, folder);

    public string Title => Kind switch
    {
        KeepRuleKind.Smart => "Keep the original",
        KeepRuleKind.Newest => "Keep newest",
        KeepRuleKind.Oldest => "Keep oldest",
        _ => $"Keep in {Path.GetFileName(Folder?.TrimEnd('\\') ?? "")}",
    };
}

public static class DuplicateSelection
{
    /// <summary>
    /// Index of the copy to keep. Copies inside projects are preferred as keepers: removing one
    /// of those can break a build, removing the loose copy cannot.
    /// </summary>
    public static int KeeperIndex(DuplicateGroup group, KeepRule rule, PathEnvironment env)
    {
        var files = group.Files;
        if (files.Count <= 1) return 0;
        var smartOrder = Enumerable.Range(0, files.Count).OrderBy(i => i, Comparer<int>.Create((a, b) => SmartCompare(files[a], files[b], env))).ToList();
        int Rank(int i) => smartOrder.IndexOf(i);
        var inProject = Enumerable.Range(0, files.Count).Where(i => files[i].InProject).ToList();
        var candidates = inProject.Count > 0 ? inProject : Enumerable.Range(0, files.Count).ToList();

        return rule.Kind switch
        {
            KeepRuleKind.Newest => candidates.OrderByDescending(i => files[i].ModifiedUtc).ThenBy(Rank).First(),
            KeepRuleKind.Oldest => candidates.OrderBy(i => files[i].ModifiedUtc).ThenBy(Rank).First(),
            KeepRuleKind.InFolder when rule.Folder != null =>
                (candidates.Where(i => PathUtil.IsStrictlyInside(files[i].Path, rule.Folder)).ToList() is { Count: > 0 } inside ? inside : candidates)
                .OrderBy(Rank).First(),
            _ => candidates.OrderBy(Rank).First(),
        };
    }

    /// <summary>
    /// Paths to pre-select: every copy except the keeper, minus copies in projects and copies the
    /// removal policy refuses. Never returns every copy of a group.
    /// </summary>
    public static HashSet<string> AutoSelect(IEnumerable<DuplicateGroup> groups, KeepRule rule, PathEnvironment env, Func<DuplicateFile, bool> isRemovable)
    {
        var selected = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var g in groups)
        {
            var keeper = KeeperIndex(g, rule, env);
            for (int i = 0; i < g.Files.Count; i++)
            {
                var f = g.Files[i];
                if (i != keeper && !f.InProject && isRemovable(f)) selected.Add(f.Path);
            }
        }
        return selected;
    }

    /// <summary>Negative when <paramref name="a"/> is the better keeper.</summary>
    public static int SmartCompare(DuplicateFile a, DuplicateFile b, PathEnvironment env)
    {
        int pa = Penalty(a, env), pb = Penalty(b, env);
        if (pa != pb) return pa.CompareTo(pb);
        if (a.ModifiedUtc != b.ModifiedUtc) return a.ModifiedUtc.CompareTo(b.ModifiedUtc);
        int da = a.Path.Count(c => c == '\\'), db = b.Path.Count(c => c == '\\');
        if (da != db) return da.CompareTo(db);
        return string.Compare(a.Path, b.Path, StringComparison.OrdinalIgnoreCase);
    }

    static readonly HashSet<string> StrayFolders = new(StringComparer.OrdinalIgnoreCase) { "tmp", "temp", "backup", "backups", "old", "copies", "copy" };

    /// <summary>Higher means "looks more like a stray copy".</summary>
    public static int Penalty(DuplicateFile f, PathEnvironment env)
    {
        int score = 0;
        if (PathUtil.IsStrictlyInside(f.Path, env.Downloads)) score += 3;
        if (PathUtil.IsStrictlyInside(f.Path, env.Desktop)) score += 1;
        if (f.Folder.Split('\\').Any(StrayFolders.Contains)) score += 1;
        if (LooksLikeCopy(f.Name)) score += 2;
        return score;
    }

    /// <summary>"report - Copy.pdf", "report - Copy (2).pdf", "report (1).pdf", "Copy of report.pdf", "report copy 2.pdf".</summary>
    public static bool LooksLikeCopy(string name)
    {
        var stem = Path.GetFileNameWithoutExtension(name);
        if (string.IsNullOrEmpty(stem)) stem = name;
        var s = stem.ToLowerInvariant().Trim();
        if (s.StartsWith("copy of ")) return true;
        if (s.EndsWith(" - copy") || s.EndsWith(" copy")) return true;
        // " - Copy (2)" / " copy 2"
        var m = System.Text.RegularExpressions.Regex.IsMatch(s, @"(\s-\s|\s)copy(\s\(\d{1,3}\)|\s\d{1,3})$");
        if (m) return true;
        // " (1)" with a short number at the end.
        return System.Text.RegularExpressions.Regex.IsMatch(s, @"\s\(\d{1,3}\)$");
    }
}

/// <summary>
/// What the Duplicates screen hands to SafeRemover, after checking every group again: at least
/// one unselected copy must still exist unchanged, and a selected copy is only removed if its
/// size and modification time are what they were when it was hashed.
/// </summary>
public sealed record DuplicateRemovalPlan(IReadOnlyList<ScanItem> Items, IReadOnlyList<(string Path, string Reason)> Skipped)
{
    public long Bytes => Items.Sum(i => i.SizeBytes);

    public static DuplicateRemovalPlan Make(IEnumerable<DuplicateGroup> groups, ISet<string> selection, PathEnvironment env,
        string moduleId = "duplicates", Func<DuplicateFile, bool>? unchanged = null)
    {
        unchanged ??= IsUnchanged;
        var items = new List<ScanItem>();
        var skipped = new List<(string, string)>();
        foreach (var g in groups)
        {
            var chosen = g.Files.Where(f => selection.Contains(f.Path)).ToList();
            if (chosen.Count == 0) continue;
            var kept = g.Files.Where(f => !selection.Contains(f.Path)).ToList();
            var keeper = kept.FirstOrDefault(unchanged);
            if (keeper == null)
            {
                var reason = kept.Count == 0 ? "Every copy was selected; one copy is always kept" : "The copy you keep changed or is gone; rescan first";
                skipped.AddRange(chosen.Select(c => (c.Path, reason)));
                continue;
            }
            foreach (var f in chosen)
            {
                if (!unchanged(f)) { skipped.Add((f.Path, "Changed since the scan")); continue; }
                items.Add(new ScanItem
                {
                    Path = f.Path,
                    SizeBytes = f.Allocated,
                    ModuleId = moduleId,
                    CategoryId = "duplicate",
                    Risk = Risk.Review,
                    Reason = "Identical to " + env.Pretty(keeper.Path),
                    LastUsed = new DateTimeOffset(f.ModifiedUtc, TimeSpan.Zero),
                    ModifiedAtScan = new DateTimeOffset(f.ModifiedUtc, TimeSpan.Zero),
                    Mode = RemovalMode.Trash,
                }.Normalized());
            }
        }
        return new DuplicateRemovalPlan(items, skipped);
    }

    public static bool IsUnchanged(DuplicateFile f)
    {
        try
        {
            var fi = new FileInfo(f.Path);
            if (!fi.Exists || fi.Length != f.Length) return false;
            return Math.Abs((fi.LastWriteTimeUtc - f.ModifiedUtc).TotalSeconds) < 2;
        }
        catch { return false; }
    }
}
