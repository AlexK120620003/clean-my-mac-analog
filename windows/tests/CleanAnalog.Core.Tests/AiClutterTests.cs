using System.Text.Json;
using CleanAnalog.Core.AiClutter;
using CleanAnalog.Core.FileSystem;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Safety;
using CleanAnalog.Core.Services;

namespace CleanAnalog.Core.Tests;

public class AiCatalogTests
{
    [Fact]
    public void BuiltInCatalogIsConsistent()
    {
        var c = AiCatalog.LoadBuiltIn();
        Assert.NotEmpty(c.Tools);
        Assert.NotEmpty(c.Rules);
        Assert.Equal(c.Rules.Count, c.Rules.Select(r => r.Id).Distinct().Count());
        foreach (var r in c.Rules)
        {
            Assert.NotNull(c.Tool(r.Tool));
            Assert.NotEmpty(r.Paths);
            Assert.False(string.IsNullOrWhiteSpace(r.Reason));
            // Models and chats are never Safe; caches, logs and old versions are.
            if (r.Kind is AiKind.Model or AiKind.History or AiKind.Vm) Assert.Equal(Risk.Review, r.Kind.RiskOf());
        }
    }

    [Fact]
    public void NoRuleRootsAreShallow()
    {
        using var m = new TempMachine();
        var policy = new SafetyPolicy(m.Env);
        foreach (var r in AiCatalog.LoadBuiltIn().Rules)
            foreach (var p in r.Paths)
            {
                var expanded = m.Env.Expand(p.Replace("%DOCUMENTS%", m.Env.Documents, StringComparison.OrdinalIgnoreCase));
                Assert.NotNull(expanded);
                Assert.False(policy.IsShallow(PathGlob.FixedPrefix(expanded!)), $"{r.Id}: {p}");
            }
    }

    [Theory]
    [InlineData("github.copilot-chat-0.22.4", "github.copilot-chat", "0.22.4")]
    [InlineData("github.copilot-1.250.0", "github.copilot", "1.250.0")]
    [InlineData("anthropic.claude-code-2.0.31-win32-x64", "anthropic.claude-code", "2.0.31")]
    [InlineData("2.0.14", "2.0.14", null)]
    [InlineData("no-version-here", "no-version-here", null)]
    public void SplitsVersions(string name, string id, string? version)
    {
        var (i, v) = AiClutterScanner.SplitVersion(name);
        Assert.Equal(id, i);
        Assert.Equal(version, v?.ToString());
    }

    [Fact]
    public void OllamaNamesAndManifests()
    {
        Assert.Equal("llama3.2:3b", AiClutterScanner.OllamaDisplayName(["registry.ollama.ai", "library", "llama3.2", "3b"]));
        Assert.Equal("jmorgan/mixtral:latest", AiClutterScanner.OllamaDisplayName(["registry.ollama.ai", "jmorgan", "mixtral", "latest"]));
        Assert.Equal("hf.co/bartowski/Qwen-GGUF:Q4_K_M", AiClutterScanner.OllamaDisplayName(["hf.co", "bartowski", "Qwen-GGUF", "Q4_K_M"]));

        var a = "sha256:" + new string('a', 64);
        var b = "sha256:" + new string('b', 64);
        var digests = AiClutterScanner.ParseManifest($$"""{"config":{"digest":"{{a}}"},"layers":[{"digest":"{{b}}"},{"digest":"sha256:../../evil"}]}""");
        Assert.Equal([a, b], digests);
        Assert.Null(AiClutterScanner.ParseManifest("not json"));
        Assert.Null(AiClutterScanner.ParseManifest("{}"));
        Assert.Equal("meta-llama/Llama-3.2-1B (model)", AiClutterScanner.HuggingFaceName("models--meta-llama--Llama-3.2-1B"));
    }

    [Fact]
    public void GlobExpandsWildcardSegments()
    {
        using var m = new TempMachine();
        m.File(Path.Combine(m.Env.UserProfile, ".vscode", "extensions", "github.copilot-1.0.0", "a.js"));
        m.File(Path.Combine(m.Env.UserProfile, ".vscode", "extensions", "github.copilot-chat-0.1.0", "a.js"));
        m.File(Path.Combine(m.Env.UserProfile, ".vscode", "extensions", "ms-python.python-1.0.0", "a.js"));
        var found = PathGlob.Expand(Path.Combine(m.Env.UserProfile, ".vscode", "extensions", "github.copilot-*")).Select(g => Path.GetFileName(g.Path)).OrderBy(x => x).ToList();
        Assert.Equal(["github.copilot-1.0.0", "github.copilot-chat-0.1.0"], found);
        Assert.Equal(Path.Combine(m.Env.UserProfile, ".vscode", "extensions"), PathGlob.FixedPrefix(Path.Combine(m.Env.UserProfile, ".vscode", "extensions", "github.copilot-*")));
    }
}

public class AiClutterScannerTests
{
    static string Digest(char c) => "sha256:" + new string(c, 64);

    static void Model(TempMachine m, string[] rel, params (string Digest, int Bytes)[] layers)
    {
        var models = Path.Combine(m.Env.UserProfile, ".ollama", "models");
        foreach (var (d, b) in layers) m.File(Path.Combine(models, "blobs", d.Replace(':', '-')), b);
        var mp = Path.Combine(new[] { models, "manifests" }.Concat(rel).ToArray());
        Directory.CreateDirectory(Path.GetDirectoryName(mp)!);
        File.WriteAllText(mp, JsonSerializer.Serialize(new { config = new { digest = layers[0].Digest }, layers = layers.Skip(1).Select(l => new { digest = l.Digest }) }));
    }

    static AiClutterScanner Scanner(TempMachine m, params string[] running) =>
        new(AiCatalog.LoadBuiltIn(), m.Env, new SafetyPolicy(m.Env), new StaticProcessNames(running), new DirectorySizer(new RoundedAllocatedSize()));

    [Fact]
    public void OllamaModelsKeepSharedBlobs()
    {
        using var m = new TempMachine();
        Model(m, ["registry.ollama.ai", "library", "llama3.2", "3b"], (Digest('1'), 100), (Digest('2'), 50_000), (Digest('9'), 3000));
        Model(m, ["registry.ollama.ai", "library", "qwen", "1b"], (Digest('3'), 100), (Digest('4'), 20_000), (Digest('9'), 3000));
        var s = Scanner(m);
        var r = s.Scan();
        var llama = Assert.Single(r.Result.Items, i => i.Name == "llama3.2:3b");
        Assert.Equal(Risk.Review, llama.Risk);
        Assert.False(llama.SelectedByDefault);
        Assert.Contains("Shares", llama.Detail);
        var parts = r.Parts[llama.Id];
        Assert.Equal(3, parts.Count); // manifest + config + weights, not the shared layer
        Assert.DoesNotContain(parts, p => p.Path.Contains(new string('9', 64)));
        var policy = new SafetyPolicy(m.Env);
        var scope = s.Scope(parts);
        Assert.All(parts, p => Assert.True(policy.Check(p.Path, scope).Allowed, p.Path));
    }

    [Fact]
    public void CachesAreSafeOldVersionsKeepNewestAndRunningToolsAreLeftAlone()
    {
        using var m = new TempMachine();
        m.File(Path.Combine(m.Env.RoamingAppData, "Claude", "Cache", "data_0"), 5000);
        m.File(Path.Combine(m.Env.RoamingAppData, "Claude", "Code Cache", "js"), 5000);
        m.File(Path.Combine(m.Env.UserProfile, ".vscode", "extensions", "github.copilot-chat-0.22.4", "x.js"), 4000);
        m.File(Path.Combine(m.Env.UserProfile, ".vscode", "extensions", "github.copilot-chat-0.23.2", "x.js"), 4000);
        m.File(Path.Combine(m.Env.UserProfile, ".vscode", "extensions", "github.copilot-1.250.0", "x.js"), 4000);
        m.File(Path.Combine(m.Env.UserProfile, ".cache", "huggingface", "hub", "models--openai--whisper-small", "blobs", "b"), 9000);
        m.File(Path.Combine(m.Env.RoamingAppData, "Cursor", "Cache", "data_0"), 5000);

        var r = Scanner(m, "cursor.exe").Scan();
        var items = r.Result.Items;

        var claudeCache = Assert.Single(items, i => i.CategoryId == "claude" && i.Name == "App cache");
        Assert.Equal(Risk.Safe, claudeCache.Risk);
        Assert.True(claudeCache.SelectedByDefault);
        Assert.Equal(2, r.Parts[claudeCache.Id].Count);

        var old = Assert.Single(items, i => i.CategoryId == "vscode");
        Assert.EndsWith("github.copilot-chat-0.22.4", old.Path);

        var hf = Assert.Single(items, i => i.CategoryId == "huggingface");
        Assert.Equal("openai/whisper-small (model)", hf.Name);
        Assert.False(hf.SelectedByDefault);

        var cursor = Assert.Single(items, i => i.CategoryId == "cursor");
        Assert.Equal("running", cursor.Tag);
        Assert.False(cursor.SelectedByDefault);
        Assert.Contains("cursor", r.RunningTools);
    }
}
