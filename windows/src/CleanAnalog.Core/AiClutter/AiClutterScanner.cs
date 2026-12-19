using System.Text.Json;
using System.Text.RegularExpressions;
using CleanAnalog.Core.FileSystem;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Safety;
using CleanAnalog.Core.Services;

namespace CleanAnalog.Core.AiClutter;

/// <summary>
/// One AI Clutter scan: rows as <see cref="ScanItem"/>s plus, for rows made of several files or
/// folders (an Ollama model = manifest + its own blobs; "App cache" = several cache folders), the
/// parts that are actually removed.
/// </summary>
public sealed record AiClutterResult(ScanResult Result, IReadOnlyDictionary<string, IReadOnlyList<ScanItem>> Parts, IReadOnlySet<string> RunningTools)
{
    /// <summary>The items to hand to SafeRemover for these rows (parts replace their row).</summary>
    public IReadOnlyList<ScanItem> Expand(IEnumerable<ScanItem> rows) =>
        rows.SelectMany(r => Parts.TryGetValue(r.Id, out var p) ? p : [r]).ToList();
}

public sealed partial class AiClutterScanner
{
    public const string ModuleId = "aiClutter";

    readonly AiCatalog _catalog;
    readonly PathEnvironment _env;
    readonly SafetyPolicy _policy;
    readonly IProcessNames _processes;
    readonly DirectorySizer _sizer;

    public AiClutterScanner(AiCatalog catalog, PathEnvironment env, SafetyPolicy policy, IProcessNames processes, DirectorySizer sizer)
    {
        _catalog = catalog; _env = env; _policy = policy; _processes = processes; _sizer = sizer;
    }

    public string OllamaModelsRoot => Path.Combine(_env.UserProfile, AiCatalog.OllamaModelsRelative);

    string? ExpandPattern(string pattern) => _env.Expand(pattern.Replace("%DOCUMENTS%", _env.Documents, StringComparison.OrdinalIgnoreCase));

    /// <summary>Everything AI Clutter may remove from: the fixed folders of the catalog, Ollama's manifests and blobs.</summary>
    public RemovalScope Scope(IEnumerable<ScanItem> parts)
    {
        var roots = parts.Where(p => p.Root != null).Select(p => p.Root!).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        bool userData = roots.Any(r => IsUserData(r));
        return new RemovalScope { AllowedRoots = roots, AllowsUserData = userData };
    }

    bool IsUserData(string path) =>
        new[] { _env.Documents, _env.Desktop, _env.Pictures, _env.Videos, _env.Music, _env.Downloads }.Any(u => PathUtil.IsSameOrInside(path, u));

    bool Allowed(string path, string root) =>
        _policy.Check(path, new RemovalScope { AllowedRoots = [root], AllowsUserData = IsUserData(root) }).Allowed;

    public AiClutterResult Scan(IProgress<ScanProgress>? progress = null, CancellationToken ct = default)
    {
        var started = DateTimeOffset.Now;
        var rows = new List<ScanItem>();
        var parts = new Dictionary<string, IReadOnlyList<ScanItem>>();
        var inaccessible = new List<string>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var running = _processes.Running();
        var runningTools = _catalog.Tools.Where(t => t.Processes.Any(p => running.Contains(p.ToLowerInvariant()))).Select(t => t.Id).ToHashSet();
        long bytes = 0;

        // Ollama: models from manifests.
        progress?.Report(new ScanProgress(OllamaModelsRoot, 0, 0, 0, "Ollama"));
        foreach (var (row, rowParts) in OllamaModels(runningTools.Contains(AiCatalog.OllamaTool), ct))
        {
            rows.Add(row); parts[row.Id] = rowParts; bytes += row.SizeBytes;
            foreach (var p in rowParts) seen.Add(p.Path);
        }

        var rules = _catalog.Rules;
        for (int ri = 0; ri < rules.Count; ri++)
        {
            ct.ThrowIfCancellationRequested();
            var rule = rules[ri];
            var tool = _catalog.Tool(rule.Tool);
            if (tool == null) continue;
            bool isRunning = runningTools.Contains(tool.Id);
            progress?.Report(new ScanProgress(null, rows.Count, bytes, (double)ri / rules.Count, tool.Name));

            var matches = new List<(string Path, bool IsDir, string Root, long Size, DateTime Modified)>();
            foreach (var pattern in rule.Paths)
            {
                var expanded = ExpandPattern(pattern);
                if (expanded == null) continue;
                var root = PathGlob.FixedPrefix(expanded);
                if (_policy.IsShallow(root)) continue;
                foreach (var m in PathGlob.Expand(expanded, inaccessible, ct))
                {
                    var name = Path.GetFileName(m.Path);
                    if (rule.Exclude.Any(x => PathUtil.GlobMatch(name, x))) continue;
                    if (!seen.Add(m.Path)) continue;
                    if (!Allowed(m.Path, root)) continue;
                    var size = _sizer.Measure(m.Path, ct);
                    if (size.Bytes <= 0) continue;
                    var modified = size.NewestWriteUtc != DateTime.MinValue ? size.NewestWriteUtc : SafeWrite(m.Path);
                    matches.Add((m.Path, m.IsDirectory, root, size.Bytes, modified));
                }
            }
            if (matches.Count == 0) continue;
            if (rule.KeepNewest) matches = DropNewest(matches, rule.VersionGroup);
            if (matches.Count == 0) continue;

            var risk = rule.Kind.RiskOf();
            bool preselect = risk == Risk.Safe && !isRunning;
            ScanItem Part(string path, bool isDir, string root, long size, DateTime modified, string? label = null) => new ScanItem
            {
                Path = path,
                Name = label ?? "",
                SizeBytes = size,
                IsDirectory = isDir,
                ModuleId = ModuleId,
                CategoryId = tool.Id,
                Risk = risk,
                SelectedByDefault = preselect,
                Reason = L.T(rule.Reason),
                LastUsed = Utc(modified),
                Root = root,
                Mode = RemovalMode.Trash,
                Tag = isRunning ? "running" : rule.Kind.ToString(),
                Detail = L.T(rule.Kind.Label()) + " · " + _env.Pretty(path),
            }.Normalized();

            if (rule.Combine != null)
            {
                var ps = matches.Select(m => Part(m.Path, m.IsDir, m.Root, m.Size, m.Modified)).ToList();
                var common = CommonParent(matches.Select(m => m.Path).ToList()) ?? matches[0].Path;
                var row = new ScanItem
                {
                    Id = ScanItem.MakeId(ModuleId, rule.Id + "|" + common),
                    Path = common,
                    Name = L.T(rule.Combine),
                    SizeBytes = ps.Sum(p => p.SizeBytes),
                    IsDirectory = true,
                    ModuleId = ModuleId,
                    CategoryId = tool.Id,
                    Risk = risk,
                    SelectedByDefault = preselect,
                    Reason = L.T(rule.Reason),
                    LastUsed = ps.Max(p => p.LastUsed),
                    Root = matches[0].Root,
                    Tag = isRunning ? "running" : rule.Kind.ToString(),
                    Detail = L.F("{0} · {1} in {2}", L.T(rule.Kind.Label()), Fmt.Count(ps.Count, "folder or file", "folders and files"), _env.Pretty(common)),
                }.Normalized();
                rows.Add(row);
                parts[row.Id] = ps;
                bytes += row.SizeBytes;
            }
            else
            {
                foreach (var m in matches)
                {
                    var label = rule.Id == "hf-hub" ? HuggingFaceName(Path.GetFileName(m.Path)) : null;
                    var row = Part(m.Path, m.IsDir, m.Root, m.Size, m.Modified, label);
                    rows.Add(row);
                    bytes += row.SizeBytes;
                }
            }
        }

        rows.Sort((a, b) => b.SizeBytes.CompareTo(a.SizeBytes));
        return new AiClutterResult(new ScanResult(rows, started, DateTimeOffset.Now, inaccessible.Distinct(StringComparer.OrdinalIgnoreCase).ToList()), parts, runningTools);
    }

    /// <summary>"models--meta-llama--Llama-3.2-1B" → "meta-llama/Llama-3.2-1B (model)".</summary>
    public static string HuggingFaceName(string folder)
    {
        var parts = folder.Split("--");
        if (parts.Length < 2) return folder;
        var kind = parts[0] switch { "models" => L.T("model"), "datasets" => L.T("dataset"), "spaces" => L.T("space"), _ => parts[0] };
        return string.Join('/', parts.Skip(1)) + $" ({kind})";
    }

    [GeneratedRegex(@"^(?<id>.+?)-(?<ver>\d+(\.\d+)*)(?<rest>[-+][\w.\-]*)?$")]
    private static partial Regex VersionSuffix();

    /// <summary>Splits "github.copilot-chat-0.22.4" into ("github.copilot-chat", 0.22.4).</summary>
    public static (string Id, Version? Version) SplitVersion(string name)
    {
        var m = VersionSuffix().Match(name);
        if (!m.Success) return (name, null);
        var ver = m.Groups["ver"].Value;
        if (!ver.Contains('.')) ver += ".0";
        return (m.Groups["id"].Value, Version.TryParse(ver, out var v) ? v : null);
    }

    static List<(string Path, bool IsDir, string Root, long Size, DateTime Modified)> DropNewest(
        List<(string Path, bool IsDir, string Root, long Size, DateTime Modified)> matches, bool byVersionGroup)
    {
        var groups = byVersionGroup
            ? matches.GroupBy(m => SplitVersion(Path.GetFileName(m.Path)).Id, StringComparer.OrdinalIgnoreCase)
            : matches.GroupBy(m => Path.GetDirectoryName(m.Path) ?? "", StringComparer.OrdinalIgnoreCase);
        var result = new List<(string, bool, string, long, DateTime)>();
        foreach (var g in groups)
        {
            var ordered = g.OrderByDescending(m => SplitVersion(Path.GetFileName(m.Path)).Version ?? new Version(0, 0))
                           .ThenByDescending(m => m.Modified).ToList();
            result.AddRange(ordered.Skip(1));
        }
        return result;
    }

    // ---------------- Ollama ----------------

    sealed record Manifest(string Name, string Path, DateTime Modified, long Size, IReadOnlyList<string> Digests);

    IEnumerable<(ScanItem Row, IReadOnlyList<ScanItem> Parts)> OllamaModels(bool running, CancellationToken ct)
    {
        var root = OllamaModelsRoot;
        var manifestsRoot = Path.Combine(root, "manifests");
        var blobsRoot = Path.Combine(root, "blobs");
        if (!Directory.Exists(manifestsRoot)) yield break;
        var manifests = new List<Manifest>();
        foreach (var file in ManifestFiles(manifestsRoot))
        {
            ct.ThrowIfCancellationRequested();
            try
            {
                var digests = ParseManifest(File.ReadAllText(file));
                if (digests == null) continue;
                var rel = Path.GetRelativePath(manifestsRoot, file).Split('\\');
                var fi = new FileInfo(file);
                manifests.Add(new Manifest(OllamaDisplayName(rel), file, fi.LastWriteTimeUtc, _sizer.Measure(file, ct).Bytes, digests));
            }
            catch { }
        }
        var users = new Dictionary<string, int>();
        foreach (var m in manifests) foreach (var d in m.Digests) users[d] = users.GetValueOrDefault(d) + 1;

        foreach (var m in manifests)
        {
            ScanItem Part(string path, long size, string r) => new ScanItem
            {
                Path = path, SizeBytes = size, ModuleId = ModuleId, CategoryId = AiCatalog.OllamaTool, Risk = Risk.Review,
                Reason = L.T(AiCatalog.OllamaReason), LastUsed = Utc(m.Modified), Root = r, Tag = running ? "running" : "Model",
            }.Normalized();
            var ps = new List<ScanItem>();
            if (Allowed(m.Path, manifestsRoot)) ps.Add(Part(m.Path, m.Size, manifestsRoot));
            long shared = 0;
            foreach (var d in m.Digests)
            {
                var blob = Path.Combine(blobsRoot, d.Replace(':', '-'));
                if (!File.Exists(blob)) continue;
                var size = _sizer.Measure(blob, ct).Bytes;
                if (users.GetValueOrDefault(d) > 1) { shared += size; continue; }
                if (Allowed(blob, blobsRoot)) ps.Add(Part(blob, size, blobsRoot));
            }
            if (ps.Count == 0) continue;
            var row = new ScanItem
            {
                Id = ScanItem.MakeId(ModuleId, "ollama:" + m.Name),
                Path = m.Path,
                Name = m.Name,
                SizeBytes = ps.Sum(p => p.SizeBytes),
                ModuleId = ModuleId,
                CategoryId = AiCatalog.OllamaTool,
                Risk = Risk.Review,
                SelectedByDefault = false,
                Reason = L.T(AiCatalog.OllamaReason),
                LastUsed = Utc(m.Modified),
                Root = manifestsRoot,
                Tag = running ? "running" : "Model",
                Detail = L.T("Model") + (shared > 0 ? " · " + L.F("Shares {0} with other models", Fmt.Bytes(shared)) : ""),
            }.Normalized();
            yield return (row, ps);
        }
    }

    /// <summary>Digests of the config and layers, or null when the text is not a manifest.</summary>
    public static IReadOnlyList<string>? ParseManifest(string json)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            var list = new List<string>();
            if (doc.RootElement.TryGetProperty("config", out var cfg) && cfg.ValueKind == JsonValueKind.Object &&
                cfg.TryGetProperty("digest", out var cd) && cd.GetString() is { Length: > 0 } c) list.Add(c);
            if (doc.RootElement.TryGetProperty("layers", out var layers) && layers.ValueKind == JsonValueKind.Array)
                foreach (var l in layers.EnumerateArray())
                    if (l.TryGetProperty("digest", out var ld) && ld.GetString() is { Length: > 0 } d) list.Add(d);
            return list.Count == 0 ? null : list.Distinct().Where(IsDigest).ToList();
        }
        catch (JsonException) { return null; }
    }

    static bool IsDigest(string d) => d.StartsWith("sha256:", StringComparison.Ordinal) && d.Length == 71 && d[7..].All(Uri.IsHexDigit);

    /// <summary>
    /// ["registry.ollama.ai","library","llama3.2","3b"] → "llama3.2:3b";
    /// ["registry.ollama.ai","jmorgan","mixtral","latest"] → "jmorgan/mixtral:latest";
    /// ["hf.co","bartowski","Qwen-GGUF","Q4_K_M"] → "hf.co/bartowski/Qwen-GGUF:Q4_K_M".
    /// </summary>
    public static string OllamaDisplayName(IReadOnlyList<string> components)
    {
        if (components.Count < 2) return string.Join('/', components);
        var path = components.Take(components.Count - 1).ToList();
        if (path[0] == "registry.ollama.ai")
        {
            path.RemoveAt(0);
            if (path.Count > 1 && path[0] == "library") path.RemoveAt(0);
        }
        return string.Join('/', path) + ":" + components[^1];
    }

    static IEnumerable<string> ManifestFiles(string root)
    {
        var stack = new Stack<(string, int)>();
        stack.Push((root, 0));
        while (stack.Count > 0)
        {
            var (dir, depth) = stack.Pop();
            if (depth > 6) continue;
            List<FileSystemInfo> entries;
            try { entries = new DirectoryInfo(dir).EnumerateFileSystemInfos().ToList(); } catch { continue; }
            foreach (var e in entries.OrderBy(e => e.Name, StringComparer.Ordinal))
            {
                if (e.Name.StartsWith('.') || (e.Attributes & FileAttributes.ReparsePoint) != 0) continue;
                if (e is DirectoryInfo) stack.Push((e.FullName, depth + 1)); else yield return e.FullName;
            }
        }
    }

    static string? CommonParent(IReadOnlyList<string> paths)
    {
        if (paths.Count == 0) return null;
        var first = Path.GetDirectoryName(paths[0]);
        if (paths.Count == 1) return first;
        var segs = paths.Select(p => PathUtil.Normalize(p).Split('\\')).ToList();
        int n = 0;
        while (segs.All(s => s.Length > n + 1 && string.Equals(s[n], segs[0][n], StringComparison.OrdinalIgnoreCase))) n++;
        return n == 0 ? null : string.Join('\\', segs[0].Take(n));
    }

    static DateTime SafeWrite(string p) { try { return File.GetLastWriteTimeUtc(p); } catch { return DateTime.UtcNow; } }
    static DateTimeOffset Utc(DateTime d) => new(DateTime.SpecifyKind(d, DateTimeKind.Utc));
}
