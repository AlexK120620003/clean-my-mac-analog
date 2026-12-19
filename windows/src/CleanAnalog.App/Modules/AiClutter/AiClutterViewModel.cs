using System.IO;
using System.Text.Json;
using CleanAnalog.App.Modules.Common;
using CleanAnalog.App.Services;
using CleanAnalog.Core.AiClutter;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Safety;
using CleanAnalog.Core.Services;

namespace CleanAnalog.App.Modules.AiClutter;

/// <summary>AI Clutter (spec 9): local models, caches, logs, old versions and chats of AI tools.</summary>
public sealed class AiClutterViewModel : PartsReviewViewModel
{
    public static AiClutterViewModel Shared { get; } = new();
    static readonly Lazy<AiCatalog> CatalogLazy = new(AiCatalog.LoadBuiltIn);
    public static AiCatalog Catalog => CatalogLazy.Value;

    public override string ModuleId => AiClutterScanner.ModuleId;
    public override string Title => L.T("AI Clutter");
    public override string Subtitle => L.T("Local models, caches and old versions of AI tools.");
    public override string EmptyMessage => L.T("Finds models of Ollama, LM Studio, Hugging Face, PyTorch, ComfyUI and others in their default folders, plus caches, logs and old versions of Claude, Cursor and Windsurf. Models are never selected for you.");
    public override string EmptyGlyph => "\uE99A";
    public override string NothingFoundText => L.T("No AI models or caches found.");

    AiClutterScanner? _scanner;
    IReadOnlySet<string> _running = new HashSet<string>();

    internal static AiClutterScanner CreateScanner(AppServices s)
    {
        IProcessNames procs = s.IsDemo ? new StaticProcessNames("cursor.exe") : s.Processes;
        return new AiClutterScanner(Catalog, s.Env, s.Policy, procs, s.Sizer);
    }

    protected override Task<ScanResult> ScanCoreAsync(IProgress<ScanProgress> progress, CancellationToken ct)
    {
        AiClutterDemo.Ensure(S.Env);
        _scanner = CreateScanner(S);
        var r = _scanner.Scan(progress, ct);
        Use(r);
        return Task.FromResult(r.Result);
    }

    internal void Use(AiClutterResult r)
    {
        Parts = r.Parts;
        _running = r.RunningTools;
    }

    protected override string GroupKeyOf(ScanItem item) => item.CategoryId;

    protected override (string Name, string Description, string Glyph) GroupInfo(string key, ScanItem sample)
    {
        var tool = Catalog.Tool(key);
        var name = tool == null ? key : L.T(tool.Name);
        var desc = L.T(tool?.Summary ?? "");
        if (_running.Contains(key)) desc += " " + L.F("{0} is running, so its files are left alone until you quit it.", name);
        return (name, desc, "\uE99A");
    }

    protected override string GroupNameOf(ScanItem item) => Catalog.Tool(item.CategoryId) is { } t ? L.T(t.Name) : L.T("the app");

    protected override RemovalScope ScopeFor(IReadOnlyList<ScanItem> items) => (_scanner ?? CreateScanner(S)).Scope(items);

    protected override void OnScanned(ScanResult result) =>
        S.Badges.Set(ModuleId, result.Items.Count == 0 ? null : Fmt.Bytes(result.TotalBytes));
}

/// <summary>AI Clutter as a Smart Scan area (read-only).</summary>
public sealed class AiClutterSmartScan : ISmartScanSource
{
    public string ModuleId => AiClutterScanner.ModuleId;
    public int Order => 45;

    public Task<SmartScanFinding?> ScanAsync(IProgress<ScanProgress>? progress, CancellationToken ct) => Task.Run(() =>
    {
        var s = AppServices.Current;
        AiClutterDemo.Ensure(s.Env);
        var r = AiClutterViewModel.CreateScanner(s).Scan(progress, ct);
        Ui.Post(() => { AiClutterViewModel.Shared.Use(r); AiClutterViewModel.Shared.LoadResult(r.Result); });
        var items = r.Result.Items;
        var models = items.Where(i => i.Risk == Risk.Review).ToList();
        var safe = items.Where(i => i.Risk == Risk.Safe && i.SelectedByDefault).ToList();
        var modelBytes = Fmt.Bytes(models.Sum(m => m.SizeBytes));
        string summary = items.Count == 0 ? L.T("No AI models or caches found.")
            : safe.Count > 0 ? L.F("{0} of models and chats to review, {1} of caches and old versions.", modelBytes, Fmt.Bytes(safe.Sum(i => i.SizeBytes)))
            : L.F("{0} of models and chats to review.", modelBytes);
        // Safe rows stand for several files: Run safe actions only touches System Junk, so no items are offered here.
        return (SmartScanFinding?)new SmartScanFinding(ModuleId, "AI Clutter", summary, r.Result.TotalBytes, items.Count, [], models.Count > 0);
    }, ct);
}

/// <summary>Demo models and caches. Sizes are kept moderate: the demo machine lives on the real disk.</summary>
public sealed class AiClutterDemo : IDemoSeed
{
    public void Seed(PathEnvironment env) => Ensure(env);

    public static void Ensure(PathEnvironment env) => DemoOnce.Ensure(env, "aiclutter-1", e =>
    {
        const long MB = 1_000_000;
        var home = e.UserProfile;
        // Ollama: two models sharing one layer.
        var models = Path.Combine(home, ".ollama", "models");
        string Blob(string seed) => "sha256:" + Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(seed))).ToLowerInvariant();
        void Model(string[] rel, (string Digest, long Bytes)[] layers)
        {
            foreach (var (dg, b) in layers)
            {
                var bp = Path.Combine(models, "blobs", dg.Replace(':', '-'));
                if (!File.Exists(bp)) DemoSeeder.WriteFile(bp, b, 40);
            }
            var manifest = new { schemaVersion = 2, config = new { digest = layers[0].Digest, size = 485 }, layers = layers.Skip(1).Select(l => new { digest = l.Digest, size = l.Bytes }) };
            var mp = Path.Combine(new[] { models, "manifests" }.Concat(rel).ToArray());
            Directory.CreateDirectory(Path.GetDirectoryName(mp)!);
            File.WriteAllText(mp, JsonSerializer.Serialize(manifest));
            File.SetLastWriteTime(mp, DateTime.Now.AddDays(-40));
        }
        var license = (Blob("license"), 12_000L);
        Model(["registry.ollama.ai", "library", "llama3.2", "3b"], [(Blob("cfg-llama"), 600L), (Blob("llama3.2-weights"), 1300 * MB), license]);
        Model(["registry.ollama.ai", "library", "qwen2.5-coder", "1.5b"], [(Blob("cfg-qwen"), 600L), (Blob("qwen-weights"), 640 * MB), license]);
        DemoSeeder.WriteFile(Path.Combine(e.LocalAppData, "Ollama", "server.log"), 6 * MB, 1);
        DemoSeeder.WriteFile(Path.Combine(e.LocalAppData, "Ollama", "app.log"), 2 * MB, 1);
        // Hugging Face and PyTorch.
        DemoSeeder.WriteFile(Path.Combine(home, ".cache", "huggingface", "hub", "models--sentence-transformers--all-MiniLM-L6-v2", "blobs", "a1"), 90 * MB, 120);
        DemoSeeder.WriteFile(Path.Combine(home, ".cache", "huggingface", "hub", "models--openai--whisper-small", "blobs", "b1"), 480 * MB, 60);
        DemoSeeder.WriteFile(Path.Combine(home, ".cache", "huggingface", "hub", "datasets--squad", "blobs", "c1"), 35 * MB, 200);
        DemoSeeder.WriteFile(Path.Combine(home, ".cache", "huggingface", "xet", "chunk-cache", "x1"), 120 * MB, 20);
        DemoSeeder.WriteFile(Path.Combine(home, ".cache", "torch", "hub", "checkpoints", "resnet50-0676ba61.pth"), 102 * MB, 300);
        // LM Studio.
        DemoSeeder.WriteFile(Path.Combine(home, ".lmstudio", "models", "lmstudio-community", "Phi-3.5-mini-instruct-GGUF", "Phi-3.5-mini-instruct-Q4_K_M.gguf"), 720 * MB, 75);
        DemoSeeder.WriteFile(Path.Combine(home, ".lmstudio", "server-logs", "2026-11", "server.log"), 3 * MB, 30);
        // ComfyUI.
        DemoSeeder.WriteFile(Path.Combine(home, "ComfyUI", "models", "checkpoints", "sd_xl_base_1.0.safetensors"), 900 * MB, 150);
        DemoSeeder.WriteFile(Path.Combine(home, "ComfyUI", "models", "loras", "detail-tweaker.safetensors"), 140 * MB, 90);
        DemoSeeder.WriteFile(Path.Combine(home, "ComfyUI", "models", "checkpoints", "put_checkpoints_here"), 0, 150);
        // Claude desktop and Claude Code.
        foreach (var c in new[] { "Cache", "Code Cache", "GPUCache" })
            DemoSeeder.WriteFile(Path.Combine(e.RoamingAppData, "Claude", c, "data_0"), (c == "Cache" ? 160 : 30) * MB, 3);
        DemoSeeder.WriteFile(Path.Combine(e.RoamingAppData, "Claude", "logs", "main.log"), 4 * MB, 2);
        DemoSeeder.WriteFile(Path.Combine(e.RoamingAppData, "Claude", "claude-code", "2.0.14", "claude.exe"), 150 * MB, 50);
        DemoSeeder.WriteFile(Path.Combine(e.RoamingAppData, "Claude", "claude-code", "2.0.31", "claude.exe"), 152 * MB, 4);
        DemoSeeder.WriteFile(Path.Combine(home, ".claude", "projects", "C--src-webapp", "session-1.jsonl"), 18 * MB, 6);
        DemoSeeder.WriteFile(Path.Combine(home, ".claude", "projects", "C--src-old-prototype", "session-1.jsonl"), 9 * MB, 140);
        DemoSeeder.WriteFile(Path.Combine(home, ".local", "share", "claude", "versions", "2.0.20", "claude.exe"), 140 * MB, 30);
        DemoSeeder.WriteFile(Path.Combine(home, ".local", "share", "claude", "versions", "2.0.31", "claude.exe"), 141 * MB, 3);
        // Cursor (running in the demo) and VS Code extensions.
        foreach (var c in new[] { "Cache", "Code Cache", "CachedData" })
            DemoSeeder.WriteFile(Path.Combine(e.RoamingAppData, "Cursor", c, "data_0"), 70 * MB, 2);
        DemoSeeder.WriteFile(Path.Combine(e.RoamingAppData, "Cursor", "logs", "20261201", "main.log"), 8 * MB, 15);
        DemoSeeder.WriteFile(Path.Combine(home, ".vscode", "extensions", "github.copilot-chat-0.22.4", "dist", "extension.js"), 60 * MB, 90);
        DemoSeeder.WriteFile(Path.Combine(home, ".vscode", "extensions", "github.copilot-chat-0.23.2", "dist", "extension.js"), 62 * MB, 10);
        DemoSeeder.WriteFile(Path.Combine(home, ".vscode", "extensions", "github.copilot-1.250.0", "dist", "extension.js"), 25 * MB, 90);
        DemoSeeder.WriteFile(Path.Combine(home, ".vscode", "extensions", "github.copilot-1.252.0", "dist", "extension.js"), 25 * MB, 10);
    });
}
