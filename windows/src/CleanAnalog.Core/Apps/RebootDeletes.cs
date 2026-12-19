using System.Text.Json;
using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Safety;
using CleanAnalog.Core.Services;

namespace CleanAnalog.Core.Apps;

/// <summary>
/// The Session Manager's PendingFileRenameOperations value: pairs of "\??\source" and target,
/// where an empty target means "delete at the next restart". MoveFileEx with
/// MOVEFILE_DELAY_UNTIL_REBOOT appends to it; Windows processes it early in the next boot.
/// </summary>
public static class PendingRenameOps
{
    public const string KeyPath = @"SYSTEM\CurrentControlSet\Control\Session Manager";
    public const string ValueName = "PendingFileRenameOperations";

    public sealed record Op(string Source, string Target)
    {
        public bool IsDelete => Target.Length == 0;
        /// <summary>The DOS path of the source ("\??\C:\x" → "C:\x").</summary>
        public string SourcePath => ToDos(Source);
    }

    public static string ToNt(string path) => @"\??\" + path;

    public static string ToDos(string ntPath)
    {
        var p = ntPath;
        if (p.StartsWith('!')) p = p[1..];
        if (p.StartsWith(@"\??\", StringComparison.Ordinal)) p = p[4..];
        return p;
    }

    /// <summary>Pairs in order. A trailing half-pair is ignored.</summary>
    public static IReadOnlyList<Op> Parse(IReadOnlyList<string>? multi)
    {
        if (multi == null) return [];
        var list = new List<Op>();
        for (int i = 0; i + 1 < multi.Count; i += 2) list.Add(new Op(multi[i], multi[i + 1]));
        return list;
    }

    public static string[] Format(IEnumerable<Op> ops) => ops.SelectMany(o => new[] { o.Source, o.Target }).ToArray();

    static bool Matches(Op o, IReadOnlySet<string> paths) => o.IsDelete && paths.Contains(PathUtil.Normalize(o.SourcePath));

    /// <summary>
    /// Removes only delete operations whose source is one of <paramref name="paths"/>; every other
    /// operation (other programs' renames and deletes, Windows Update's) stays, in order.
    /// </summary>
    public static (string[] Result, int Removed) RemoveDeletes(IReadOnlyList<string>? current, IEnumerable<string> paths)
    {
        var set = paths.Select(PathUtil.Normalize).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var ops = Parse(current);
        var keep = ops.Where(o => !Matches(o, set)).ToList();
        return (Format(keep), ops.Count - keep.Count);
    }

    /// <summary>How many of <paramref name="paths"/> are scheduled for deletion.</summary>
    public static int CountScheduled(IReadOnlyList<Op> ops, IEnumerable<string> paths)
    {
        var set = paths.Select(PathUtil.Normalize).ToHashSet(StringComparer.OrdinalIgnoreCase);
        return ops.Count(o => Matches(o, set));
    }
}

/// <summary>The list file the elevated helper reads: CleanAnalog writes it under its data folder.</summary>
public sealed record RebootList
{
    public List<string> Entries { get; init; } = [];

    static readonly JsonSerializerOptions Json = new() { WriteIndented = true };
    public static void Save(string file, RebootList list) { Directory.CreateDirectory(Path.GetDirectoryName(file)!); File.WriteAllText(file, JsonSerializer.Serialize(list, Json)); }
    public static RebootList? Load(string file) { try { return JsonSerializer.Deserialize<RebootList>(File.ReadAllText(file), Json); } catch { return null; } }

    /// <summary>
    /// What the helper accepts (checked again in the helper itself): a full local path, not a
    /// drive root, not in the Windows folder, no "..", no wildcards or device names.
    /// </summary>
    public static string? CheckEntry(string path, string windowsFolder)
    {
        if (string.IsNullOrWhiteSpace(path) || path.Length > 32_000) return "Empty or too long";
        if (!PathUtil.IsCleanAbsolute(path) || path.StartsWith(@"\\", StringComparison.Ordinal)) return "Not a full local path";
        if (path.Contains("..", StringComparison.Ordinal) || path.IndexOfAny(['*', '?', '"', '<', '>', '|']) >= 0 || path.IndexOf(':', 2) >= 0 || path.Any(char.IsControl))
            return "Not a plain path";
        if (PathUtil.IsDriveRoot(path)) return "A drive root";
        if (PathUtil.IsSameOrInside(path, windowsFolder)) return "In the Windows folder";
        return null;
    }
}

/// <summary>An item the user agreed to have deleted at the next restart.</summary>
public sealed record PendingRebootItem
{
    /// <summary>The file or folder the user saw in the review.</summary>
    public required string Path { get; init; }
    public bool IsDirectory { get; init; }
    public required string AppName { get; init; }
    public long SizeBytes { get; init; }
    /// <summary>What was registered, in order: files first, then folders from the deepest.</summary>
    public IReadOnlyList<string> Entries { get; init; } = [];
    public DateTimeOffset Added { get; init; } = DateTimeOffset.Now;
}

/// <summary>Our own list of items scheduled for deletion at restart, so they can be shown and cancelled.</summary>
public sealed class PendingRebootStore(string file)
{
    static readonly JsonSerializerOptions Json = new() { WriteIndented = true };
    public string File => file;

    public IReadOnlyList<PendingRebootItem> Load()
    {
        try { return System.IO.File.Exists(file) ? JsonSerializer.Deserialize<List<PendingRebootItem>>(System.IO.File.ReadAllText(file), Json) ?? [] : []; }
        catch { return []; }
    }

    public void Save(IReadOnlyList<PendingRebootItem> items)
    {
        if (items.Count == 0) { if (System.IO.File.Exists(file)) System.IO.File.Delete(file); return; }
        Directory.CreateDirectory(System.IO.Path.GetDirectoryName(file)!);
        System.IO.File.WriteAllText(file, JsonSerializer.Serialize(items, Json));
    }

    /// <summary>Adds items (an item already listed is replaced).</summary>
    public IReadOnlyList<PendingRebootItem> Add(IEnumerable<PendingRebootItem> items)
    {
        var list = Load().ToList();
        foreach (var i in items)
        {
            list.RemoveAll(x => PathUtil.PathEquals(x.Path, i.Path));
            list.Add(i);
        }
        Save(list);
        return list;
    }

    public IReadOnlyList<PendingRebootItem> Remove(IEnumerable<PendingRebootItem> items)
    {
        var drop = items.Select(i => PathUtil.Normalize(i.Path)).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var list = Load().Where(x => !drop.Contains(PathUtil.Normalize(x.Path))).ToList();
        Save(list);
        return list;
    }

    public sealed record Reconciled(IReadOnlyList<PendingRebootItem> Pending, IReadOnlyList<PendingRebootItem> Removed, IReadOnlyList<PendingRebootItem> NotRemoved);

    /// <summary>
    /// After a restart: items no longer scheduled and gone were removed; items no longer
    /// scheduled but still there were not (cancelled elsewhere, or Windows could not delete them).
    /// </summary>
    public static Reconciled Reconcile(IReadOnlyList<PendingRebootItem> items, IReadOnlyList<PendingRenameOps.Op> ops, Func<string, bool> exists)
    {
        var pending = new List<PendingRebootItem>();
        var removed = new List<PendingRebootItem>();
        var not = new List<PendingRebootItem>();
        foreach (var i in items)
        {
            if (PendingRenameOps.CountScheduled(ops, i.Entries) > 0) pending.Add(i);
            else if (!exists(i.Path)) removed.Add(i);
            else not.Add(i);
        }
        return new Reconciled(pending, removed, not);
    }
}

/// <summary>A file trace that could not be removed because it is in use, offered for deletion at restart.</summary>
public sealed record RebootCandidate(AppTrace Trace, string AppName, string? ProgramFolder);

public sealed record RebootPlan(IReadOnlyList<PendingRebootItem> Items, IReadOnlyList<(string Path, string Reason)> Refused)
{
    public int EntryCount => Items.Sum(i => i.Entries.Count);
    public long Bytes => Items.Sum(i => i.SizeBytes);
}

/// <summary>
/// Decides what may be deleted at restart. That deletion is permanent (no Recycle Bin), so only
/// file traces the scan already found with high confidence (or Install Tracker recorded), not
/// protected, and allowed by SafetyPolicy as a permanent removal qualify; every file and folder
/// inside a folder is checked the same way.
/// </summary>
public static class RebootDeletePlanner
{
    public const int MaxEntries = 5000;

    /// <summary>Lists a folder's contents: files first, then folders deepest first, then the folder. Null when it holds a link (junction or symlink).</summary>
    public static IReadOnlyList<string>? Expand(string folder)
    {
        var files = new List<string>();
        var dirs = new List<string>();
        if (!Walk(folder, files, dirs)) return null;
        return [.. files, .. dirs.OrderByDescending(d => d.Count(c => c == '\\')), folder];
    }

    static bool Walk(string dir, List<string> files, List<string> dirs)
    {
        try
        {
            foreach (var e in new DirectoryInfo(dir).EnumerateFileSystemInfos("*", new EnumerationOptions { RecurseSubdirectories = false, AttributesToSkip = 0 }))
            {
                if ((e.Attributes & FileAttributes.ReparsePoint) != 0) return false;
                if ((e.Attributes & FileAttributes.Directory) != 0)
                {
                    dirs.Add(e.FullName);
                    if (!Walk(e.FullName, files, dirs)) return false;
                }
                else files.Add(e.FullName);
                // Too many for one restart: the planner refuses it by count.
                if (files.Count + dirs.Count > MaxEntries) return true;
            }
            return true;
        }
        catch (Exception) { return false; }
    }

    public static RebootPlan Plan(IReadOnlyList<RebootCandidate> candidates, IReadOnlyList<AppTrace> scanned, SafetyPolicy policy, PathEnvironment env,
        Func<string, IReadOnlyList<string>?>? expand = null)
    {
        expand ??= Expand;
        var known = scanned.Where(t => t.IsFile && !t.IsProtected && (t.Confidence == TraceConfidence.High || t.Tracked)).Select(t => t.Id).ToHashSet();
        var items = new List<PendingRebootItem>();
        var refused = new List<(string, string)>();
        int total = 0;
        foreach (var c in candidates)
        {
            var t = c.Trace;
            if (!t.IsFile || t.Item == null) { refused.Add((t.Target, "Not a file or folder")); continue; }
            if (!known.Contains(t.Id)) { refused.Add((t.Target, "Not a high-confidence item of the scan")); continue; }
            var folder = c.ProgramFolder != null && AppFolder.IsSpecific(c.ProgramFolder, env) && PathUtil.IsSameOrInside(t.Target, c.ProgramFolder) ? c.ProgramFolder : null;
            var scope = TraceFiles.ScopeFor([t.Item], env, folder);
            string? Why(string p)
            {
                if (RebootList.CheckEntry(p, env.Windows) is { } bad) return bad;
                var d = policy.Check(p, scope, permanent: true);
                return d.Allowed ? null : d.Reason ?? "Not allowed";
            }
            if (Why(t.Target) is { } no) { refused.Add((t.Target, no)); continue; }
            IReadOnlyList<string> entries;
            if (t.Kind == TraceKind.Folder)
            {
                var list = expand(t.Target);
                if (list == null) { refused.Add((t.Target, "It contains links or could not be listed")); continue; }
                if (list.FirstOrDefault(p => Why(p) != null) is { } bad) { refused.Add((t.Target, $"{bad}: {Why(bad)}")); continue; }
                entries = list;
            }
            else entries = [t.Target];
            if (total + entries.Count > MaxEntries) { refused.Add((t.Target, $"Too many files (more than {MaxEntries:N0} in all)")); continue; }
            total += entries.Count;
            items.Add(new PendingRebootItem { Path = t.Target, IsDirectory = t.Kind == TraceKind.Folder, AppName = c.AppName, SizeBytes = t.SizeBytes, Entries = entries });
        }
        return new RebootPlan(items, refused);
    }
}

/// <summary>
/// Registers and cancels deletions at restart through CleanAnalog's own elevated helper (one UAC
/// prompt each). Reading what is scheduled needs no administrator rights.
/// </summary>
public sealed class RebootDeleteRegistrar(IElevatedRunner elevated, IRegistryReader registry, string helperExe, string workFolder)
{
    public IReadOnlyList<PendingRenameOps.Op> ReadScheduled()
    {
        var v = registry.Values(RegHive.LocalMachine, PendingRenameOps.KeyPath, RegView.Registry64);
        return v != null && v.TryGetValue(PendingRenameOps.ValueName, out var o) && o is string[] a ? PendingRenameOps.Parse(a) : [];
    }

    async Task<string?> Run(Func<string, string, PrivilegedCommand> make, IReadOnlyList<string> entries, CancellationToken ct)
    {
        var file = Path.Combine(workFolder, "reboot-" + DateTime.Now.ToString("yyyyMMdd-HHmmss") + "-" + Guid.NewGuid().ToString("N")[..6] + ".json");
        try
        {
            RebootList.Save(file, new RebootList { Entries = entries.ToList() });
            var r = await elevated.RunAsync(make(helperExe, file), ct);
            return r.ExitCode == 1223 ? "The administrator prompt was cancelled" : r.Ok ? null : $"The helper failed (exit code {r.ExitCode})";
        }
        catch (ArgumentException ex) { return ex.Message; }
        finally { try { File.Delete(file); } catch { } }
    }

    /// <summary>Schedules the entries; returns an error or null. Check <see cref="ReadScheduled"/> for what Windows took.</summary>
    public Task<string?> ScheduleAsync(IReadOnlyList<string> entries, CancellationToken ct = default) =>
        Run(PrivilegedCommand.ScheduleDeleteAtRestart, entries, ct);

    /// <summary>Removes only our entries from PendingFileRenameOperations.</summary>
    public Task<string?> CancelAsync(IReadOnlyList<string> entries, CancellationToken ct = default) =>
        Run(PrivilegedCommand.CancelDeleteAtRestart, entries, ct);
}
