using CleanAnalog.Core.FileSystem;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Safety;
using CleanAnalog.Core.Services;

namespace CleanAnalog.Core.Rules;

/// <summary>Hooks for rules that need code (iOS backup names, Recycle Bin sizes).</summary>
public interface ISpecialRuleHandler
{
    string Special { get; }
    IEnumerable<ScanItem> Scan(CleanupRule rule, PathEnvironment env, CancellationToken ct);
}

/// <summary>
/// Turns cleanup rules into scan items: expands wildcards, skips exclusions, running apps and
/// young files, pre-checks the safety policy (so nothing is offered that would be refused),
/// measures size on disk and drops empty matches. Each path is shown once.
/// </summary>
public sealed class RuleScanner
{
    readonly PathEnvironment _env;
    readonly SafetyPolicy _policy;
    readonly IProcessNames _processes;
    readonly DirectorySizer _sizer;
    readonly Dictionary<string, ISpecialRuleHandler> _special;
    readonly Func<DateTime> _now;

    public RuleScanner(PathEnvironment env, SafetyPolicy policy, IProcessNames processes, DirectorySizer sizer,
        IEnumerable<ISpecialRuleHandler>? special = null, Func<DateTime>? now = null)
    {
        _env = env; _policy = policy; _processes = processes; _sizer = sizer;
        _special = (special ?? []).ToDictionary(s => s.Special);
        _now = now ?? (() => DateTime.UtcNow);
    }

    public ScanResult Scan(IEnumerable<CleanupRule> rules, IProgress<ScanProgress>? progress = null, CancellationToken ct = default)
    {
        var started = DateTimeOffset.Now;
        var items = new List<ScanItem>();
        var inaccessible = new List<string>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var running = _processes.Running();
        var list = rules.ToList();
        long bytes = 0;

        for (int ri = 0; ri < list.Count; ri++)
        {
            ct.ThrowIfCancellationRequested();
            var rule = list[ri];
            progress?.Report(new ScanProgress(L.T(rule.Title), items.Count, bytes, (double)ri / Math.Max(1, list.Count), L.T(rule.GroupName)));

            if (rule.SkipIfRunning.Any(p => running.Contains(p.ToLowerInvariant()))) continue;

            if (rule.Special != null)
            {
                if (_special.TryGetValue(rule.Special, out var handler))
                {
                    foreach (var it in handler.Scan(rule, _env, ct))
                    {
                        if (!seen.Add(it.Path)) continue;
                        items.Add(it.Normalized());
                        bytes += it.SizeBytes;
                    }
                }
                continue;
            }

            foreach (var pattern in rule.Paths)
            {
                var expanded = _env.Expand(pattern);
                if (expanded == null) continue;
                foreach (var match in Expand(expanded, rule.Kind, inaccessible, ct))
                {
                    ct.ThrowIfCancellationRequested();
                    var name = Path.GetFileName(match.Path);
                    if (rule.Exclude.Any(x => PathUtil.GlobMatch(name, x))) continue;
                    if (rule.Exclude.Any(x => match.Captures.Any(c => PathUtil.GlobMatch(c, x)))) continue;
                    if (!seen.Add(match.Path)) continue;
                    if (rule.SkipIfCaptureRunning && match.Captures.Count > 0 &&
                        running.Contains(match.Captures[0].ToLowerInvariant() + ".exe")) continue;

                    if (!rule.RequiresAdmin)
                    {
                        if (!_policy.Check(match.Path, new RemovalScope { AllowedRoots = [match.Root] }).Allowed) continue;
                    }

                    var size = _sizer.Measure(match.Path, ct);
                    if (size.Bytes <= 0) continue;
                    DateTime modified = size.NewestWriteUtc;
                    if (modified == DateTime.MinValue)
                    {
                        try { modified = File.GetLastWriteTimeUtc(match.Path); } catch { modified = _now(); }
                    }
                    if (rule.MinAgeDays > 0 && (_now() - modified).TotalDays < rule.MinAgeDays) continue;

                    var item = new ScanItem
                    {
                        Path = match.Path,
                        Name = MakeLabel(rule, match, name),
                        SizeBytes = size.Bytes,
                        IsDirectory = match.IsDirectory,
                        ModuleId = rule.Module,
                        CategoryId = rule.Id,
                        Risk = rule.Risk,
                        SelectedByDefault = rule.Risk == Risk.Safe && !rule.RequiresAdmin,
                        Reason = L.T(rule.Reason),
                        LastUsed = new DateTimeOffset(DateTime.SpecifyKind(modified, DateTimeKind.Utc)),
                        RequiresAdmin = rule.RequiresAdmin,
                        Mode = rule.Mode,
                        Root = match.Root,
                        Detail = _env.Pretty(Path.GetDirectoryName(match.Path) ?? ""),
                    }.Normalized();
                    items.Add(item);
                    bytes += item.SizeBytes;
                    progress?.Report(new ScanProgress(match.Path, items.Count, bytes, (double)ri / Math.Max(1, list.Count), L.T(rule.GroupName)));
                }
            }
        }

        items.Sort((a, b) => b.SizeBytes.CompareTo(a.SizeBytes));
        return new ScanResult(items, started, DateTimeOffset.Now, inaccessible.Distinct(StringComparer.OrdinalIgnoreCase).ToList());
    }

    static string MakeLabel(CleanupRule rule, Match m, string name)
    {
        if (rule.Label == null) return name;
        // The label template is translated before the captures go in ("{0} logs"). Templates with
        // {name} hold only product names ("Chrome · {0} · {name}") and are not format strings.
        var s = (rule.Label.Contains("{name}") ? rule.Label : L.T(rule.Label)).Replace("{name}", name);
        for (int i = 0; i < m.Captures.Count; i++) s = s.Replace("{" + i + "}", m.Captures[i]);
        return s;
    }

    internal sealed record Match(string Path, bool IsDirectory, IReadOnlyList<string> Captures, string Root);

    /// <summary>
    /// Expands a pattern with wildcards in any segment. The whitelist root is the static part
    /// before the first wildcard, or, when that is too broad (AppData itself), the folder the
    /// first wildcard matched.
    /// </summary>
    internal IEnumerable<Match> Expand(string pattern, string kind, List<string> inaccessible, CancellationToken ct)
    {
        var segs = PathUtil.Normalize(pattern).Split('\\');
        int firstWild = Array.FindIndex(segs, s => s.Contains('*') || s.Contains('?'));
        if (firstWild < 0)
        {
            var p = string.Join('\\', segs);
            bool isDir = Directory.Exists(p);
            if (!isDir && !File.Exists(p)) yield break;
            if (!KindOk(kind, isDir)) yield break;
            var root = Path.GetDirectoryName(p)!;
            yield return new Match(p, isDir, [], root);
            yield break;
        }

        var baseDir = string.Join('\\', segs.Take(firstWild));
        if (baseDir.EndsWith(':')) baseDir += "\\";
        var staticRoot = baseDir;
        var frontier = new List<(string Path, List<string> Caps, string Root)> { (baseDir, [], staticRoot) };

        for (int i = firstWild; i < segs.Length; i++)
        {
            ct.ThrowIfCancellationRequested();
            var seg = segs[i];
            bool last = i == segs.Length - 1;
            var next = new List<(string, List<string>, string)>();
            foreach (var (dir, caps, root) in frontier)
            {
                if (!seg.Contains('*') && !seg.Contains('?'))
                {
                    var child = Path.Combine(dir, seg);
                    if (last)
                    {
                        bool isDir = Directory.Exists(child);
                        if (isDir || File.Exists(child)) next.Add((child, caps, root));
                    }
                    else if (Directory.Exists(child) && !IsReparse(child)) next.Add((child, caps, root));
                    continue;
                }
                IEnumerable<FileSystemInfo> entries;
                try
                {
                    if (!Directory.Exists(dir)) continue;
                    entries = new DirectoryInfo(dir).EnumerateFileSystemInfos().ToList();
                }
                catch (UnauthorizedAccessException) { inaccessible.Add(dir); continue; }
                catch (IOException) { inaccessible.Add(dir); continue; }
                foreach (var e in entries)
                {
                    if (!PathUtil.GlobMatch(e.Name, seg)) continue;
                    bool isDir = e is DirectoryInfo;
                    if (!last && (!isDir || (e.Attributes & FileAttributes.ReparsePoint) != 0)) continue;
                    var newCaps = new List<string>(caps) { e.Name };
                    var newRoot = root;
                    // AppData\* style patterns: the matched app folder becomes the root.
                    if (!last && i == firstWild && _policy.IsShallow(staticRoot)) newRoot = e.FullName;
                    next.Add((e.FullName, newCaps, newRoot));
                }
            }
            frontier = next;
        }

        foreach (var (p, caps, root) in frontier)
        {
            bool isDir;
            try
            {
                var attrs = File.GetAttributes(p);
                isDir = (attrs & FileAttributes.Directory) != 0 && (attrs & FileAttributes.ReparsePoint) == 0;
            }
            catch { continue; }
            if (!KindOk(kind, isDir)) continue;
            // The last segment was static: its root is its own parent when that is deeper.
            var r = root;
            if (_policy.IsShallow(r)) r = Path.GetDirectoryName(p)!;
            yield return new Match(p, isDir, caps, r);
        }
    }

    static bool KindOk(string kind, bool isDir) => kind switch
    {
        "dir" => isDir,
        "file" => !isDir,
        _ => true,
    };

    static bool IsReparse(string p)
    {
        try { return (File.GetAttributes(p) & FileAttributes.ReparsePoint) != 0; } catch { return true; }
    }
}

public static class ScopeExtensions
{
    /// <summary>A removal scope built from the items' own whitelist roots (rule-based modules).</summary>
    public static RemovalScope ScopeFromItems(this IEnumerable<ScanItem> items, RemovalScope? extra = null)
    {
        var roots = items.Where(i => i.Root != null).Select(i => i.Root!).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        if (extra != null) roots.AddRange(extra.AllowedRoots);
        return (extra ?? new RemovalScope()) with { AllowedRoots = roots };
    }
}
