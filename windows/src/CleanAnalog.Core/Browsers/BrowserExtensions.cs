using System.Text.Json;
using CleanAnalog.Core.Paths;

namespace CleanAnalog.Core.Browsers;

public sealed record BrowserExtension
{
    public required string BrowserId { get; init; }
    public required string BrowserName { get; init; }
    public required string Id { get; init; }
    public required string Name { get; init; }
    public string? Version { get; init; }
    public string? Description { get; init; }
    public IReadOnlyList<string> Profiles { get; init; } = [];
    public bool Enabled { get; init; } = true;
    /// <summary>Can read and change data on every website.</summary>
    public bool AllSites { get; init; }
    public string? Path { get; init; }
    /// <summary>Installed by a policy (ExtensionInstallForcelist): the user cannot remove it.</summary>
    public bool ForcedByPolicy { get; init; }
    public string? ExtensionsPage { get; init; }
}

/// <summary>Reads policy-forced extension ids (HKLM/HKCU\SOFTWARE\Policies\...\ExtensionInstallForcelist).</summary>
public interface IExtensionPolicyReader
{
    IReadOnlySet<string> ForcedIds(BrowserInfo browser);
}

public sealed class NoExtensionPolicies : IExtensionPolicyReader
{
    public IReadOnlySet<string> ForcedIds(BrowserInfo browser) => new HashSet<string>();
}

/// <summary>Parsing of Chromium manifests and Firefox extensions.json. Read-only.</summary>
public static class ExtensionManifest
{
    public sealed record Parsed(string Name, string? Version, string? Description, bool AllSites, string? DefaultLocale, bool IsTheme);

    static readonly string[] AllSitePatterns = ["<all_urls>", "*://*/*", "http://*/*", "https://*/*", "*://*/", "http://*/", "https://*/"];

    public static bool IsAllSites(string pattern) => AllSitePatterns.Contains(pattern.Trim());

    /// <summary>Parses manifest.json. Names like "__MSG_appName__" are resolved through <paramref name="messages"/>.</summary>
    public static Parsed? ParseChromium(string json, Func<string, string?>? messages = null)
    {
        try
        {
            using var doc = JsonDocument.Parse(json, new JsonDocumentOptions { AllowTrailingCommas = true, CommentHandling = JsonCommentHandling.Skip });
            var r = doc.RootElement;
            if (r.ValueKind != JsonValueKind.Object) return null;
            string? Str(string key) => r.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;
            var name = Resolve(Str("name"), messages) ?? Resolve(Str("short_name"), messages);
            if (string.IsNullOrWhiteSpace(name)) return null;
            bool all = false;
            foreach (var key in new[] { "permissions", "host_permissions", "optional_host_permissions" })
            {
                if (key == "optional_host_permissions") break; // optional ones are not granted yet
                if (r.TryGetProperty(key, out var arr) && arr.ValueKind == JsonValueKind.Array)
                    all |= arr.EnumerateArray().Any(p => p.ValueKind == JsonValueKind.String && IsAllSites(p.GetString()!));
            }
            if (r.TryGetProperty("content_scripts", out var cs) && cs.ValueKind == JsonValueKind.Array)
                foreach (var s in cs.EnumerateArray())
                    if (s.ValueKind == JsonValueKind.Object && s.TryGetProperty("matches", out var m) && m.ValueKind == JsonValueKind.Array)
                        all |= m.EnumerateArray().Any(p => p.ValueKind == JsonValueKind.String && IsAllSites(p.GetString()!));
            return new Parsed(name.Trim(), Str("version"), Resolve(Str("description"), messages), all, Str("default_locale"), r.TryGetProperty("theme", out _));
        }
        catch (JsonException) { return null; }
    }

    static string? Resolve(string? value, Func<string, string?>? messages)
    {
        if (value == null) return null;
        if (value.StartsWith("__MSG_", StringComparison.Ordinal) && value.EndsWith("__", StringComparison.Ordinal) && value.Length > 8)
        {
            var key = value[6..^2];
            return messages?.Invoke(key) ?? messages?.Invoke(key.ToLowerInvariant());
        }
        return value;
    }

    /// <summary>Reads one message from _locales/&lt;locale&gt;/messages.json. Keys are case-insensitive.</summary>
    public static string? Message(string messagesJson, string key)
    {
        try
        {
            using var doc = JsonDocument.Parse(messagesJson, new JsonDocumentOptions { AllowTrailingCommas = true, CommentHandling = JsonCommentHandling.Skip });
            foreach (var p in doc.RootElement.EnumerateObject())
                if (string.Equals(p.Name, key, StringComparison.OrdinalIgnoreCase) && p.Value.TryGetProperty("message", out var m))
                    return m.GetString();
        }
        catch (JsonException) { }
        return null;
    }

    /// <summary>
    /// Enabled state from Preferences / Secure Preferences: extensions.settings.&lt;id&gt;.state (1 = on),
    /// or disable_reasons present and non-zero. Null when the id is not listed.
    /// </summary>
    public static IReadOnlyDictionary<string, bool> ChromiumEnabledStates(string preferencesJson)
    {
        var result = new Dictionary<string, bool>(StringComparer.Ordinal);
        try
        {
            using var doc = JsonDocument.Parse(preferencesJson);
            if (!doc.RootElement.TryGetProperty("extensions", out var ext) || !ext.TryGetProperty("settings", out var settings) ||
                settings.ValueKind != JsonValueKind.Object) return result;
            foreach (var e in settings.EnumerateObject())
            {
                var v = e.Value;
                if (v.ValueKind != JsonValueKind.Object) continue;
                bool? enabled = null;
                if (v.TryGetProperty("state", out var st) && st.ValueKind == JsonValueKind.Number) enabled = st.GetInt32() == 1;
                if (v.TryGetProperty("disable_reasons", out var dr))
                {
                    bool disabled = dr.ValueKind switch
                    {
                        JsonValueKind.Number => dr.GetInt32() != 0,
                        JsonValueKind.Array => dr.GetArrayLength() > 0,
                        _ => false,
                    };
                    if (disabled) enabled = false; else enabled ??= true;
                }
                if (enabled is { } b) result[e.Name] = b;
            }
        }
        catch (JsonException) { }
        return result;
    }

    public sealed record FirefoxAddon(string Id, string Name, string? Version, string? Description, bool Active, bool AllSites, string? Path);

    /// <summary>Firefox extensions.json: user-installed extensions (not themes, not built-in system add-ons).</summary>
    public static IReadOnlyList<FirefoxAddon> ParseFirefox(string json)
    {
        var list = new List<FirefoxAddon>();
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (!doc.RootElement.TryGetProperty("addons", out var addons) || addons.ValueKind != JsonValueKind.Array) return list;
            foreach (var a in addons.EnumerateArray())
            {
                string? S(JsonElement e, string k) => e.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;
                bool B(string k) => a.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.True;
                if (S(a, "type") != "extension") continue;
                var location = S(a, "location") ?? "";
                if (location.StartsWith("app-", StringComparison.Ordinal) && location is not ("app-profile" or "app-temporary")) continue; // built-in and system add-ons
                var id = S(a, "id");
                if (id == null) continue;
                string? name = null, desc = null;
                if (a.TryGetProperty("defaultLocale", out var dl) && dl.ValueKind == JsonValueKind.Object) { name = S(dl, "name"); desc = S(dl, "description"); }
                bool all = false;
                foreach (var key in new[] { "userPermissions", "optionalPermissions" })
                {
                    if (key == "optionalPermissions") break;
                    if (a.TryGetProperty(key, out var up) && up.ValueKind == JsonValueKind.Object && up.TryGetProperty("origins", out var o) && o.ValueKind == JsonValueKind.Array)
                        all |= o.EnumerateArray().Any(x => x.ValueKind == JsonValueKind.String && IsAllSites(x.GetString()!));
                }
                bool active = B("active") || (!B("userDisabled") && !B("appDisabled") && !B("softDisabled") && !a.TryGetProperty("active", out _));
                list.Add(new FirefoxAddon(id, name ?? id, S(a, "version"), desc, active, all, S(a, "path")));
            }
        }
        catch (JsonException) { }
        return list;
    }
}

/// <summary>Lists installed extensions of every known browser by reading their files. Never changes anything.</summary>
public sealed class ExtensionScanner
{
    readonly PathEnvironment _env;
    readonly IExtensionPolicyReader _policies;

    public ExtensionScanner(PathEnvironment env, IExtensionPolicyReader policies) { _env = env; _policies = policies; }

    public IReadOnlyList<BrowserExtension> Scan(CancellationToken ct = default)
    {
        var all = new List<BrowserExtension>();
        foreach (var b in BrowserCatalog.All)
        {
            ct.ThrowIfCancellationRequested();
            HashSet<string> forced;
            try { forced = _policies.ForcedIds(b).ToHashSet(StringComparer.OrdinalIgnoreCase); } catch { forced = []; }
            var found = b.Family == BrowserFamily.Firefox ? Firefox(b) : Chromium(b);
            // One row per extension per browser, whatever the number of profiles.
            foreach (var g in found.GroupBy(e => e.Id, StringComparer.OrdinalIgnoreCase))
            {
                var first = g.OrderByDescending(e => e.Version, VersionComparer.Instance).First();
                all.Add(first with
                {
                    Profiles = g.SelectMany(e => e.Profiles).Distinct().ToList(),
                    Enabled = g.Any(e => e.Enabled),
                    ForcedByPolicy = forced.Contains(first.Id),
                });
            }
        }
        return all.OrderBy(e => e.BrowserName).ThenBy(e => e.Name, StringComparer.OrdinalIgnoreCase).ToList();
    }

    List<BrowserExtension> Chromium(BrowserInfo b)
    {
        var list = new List<BrowserExtension>();
        foreach (var (profile, path) in BrowserCatalog.Profiles(b, _env))
        {
            var states = new Dictionary<string, bool>(StringComparer.Ordinal);
            foreach (var pref in new[] { "Secure Preferences", "Preferences" })
            {
                try
                {
                    var f = Path.Combine(path, pref);
                    if (!File.Exists(f)) continue;
                    foreach (var (id, on) in ExtensionManifest.ChromiumEnabledStates(ReadShared(f))) states.TryAdd(id, on);
                }
                catch { }
            }
            var extRoot = Path.Combine(path, "Extensions");
            if (!Directory.Exists(extRoot)) continue;
            IEnumerable<DirectoryInfo> ids;
            try { ids = new DirectoryInfo(extRoot).EnumerateDirectories().ToList(); } catch { continue; }
            foreach (var idDir in ids)
            {
                if (idDir.Name == "Temp") continue;
                DirectoryInfo? newest;
                try { newest = idDir.EnumerateDirectories().OrderByDescending(d => d.Name, VersionComparer.Instance).FirstOrDefault(); } catch { continue; }
                if (newest == null) continue;
                var manifest = Path.Combine(newest.FullName, "manifest.json");
                if (!File.Exists(manifest)) continue;
                ExtensionManifest.Parsed? parsed;
                try { parsed = ExtensionManifest.ParseChromium(File.ReadAllText(manifest), key => LocaleMessage(newest.FullName, key)); }
                catch { continue; }
                if (parsed == null || parsed.IsTheme) continue;
                list.Add(new BrowserExtension
                {
                    BrowserId = b.Id, BrowserName = b.Name, Id = idDir.Name, Name = parsed.Name, Version = parsed.Version,
                    Description = parsed.Description, Profiles = [profile], Enabled = states.TryGetValue(idDir.Name, out var on) ? on : true,
                    AllSites = parsed.AllSites, Path = newest.FullName, ExtensionsPage = b.ExtensionsPage,
                });
            }
        }
        return list;
    }

    static string? LocaleMessage(string extDir, string key)
    {
        foreach (var loc in new[] { "en", "en_US", "en_GB" }.Concat(SafeLocales(extDir)))
        {
            var f = Path.Combine(extDir, "_locales", loc, "messages.json");
            if (!File.Exists(f)) continue;
            try { if (ExtensionManifest.Message(File.ReadAllText(f), key) is { } m) return m; } catch { }
        }
        return null;
    }

    static IEnumerable<string> SafeLocales(string extDir)
    {
        try { return Directory.EnumerateDirectories(Path.Combine(extDir, "_locales")).Select(Path.GetFileName).Where(n => n != null).Select(n => n!).ToList(); }
        catch { return []; }
    }

    List<BrowserExtension> Firefox(BrowserInfo b)
    {
        var list = new List<BrowserExtension>();
        foreach (var (profile, path) in BrowserCatalog.Profiles(b, _env))
        {
            var f = Path.Combine(path, "extensions.json");
            if (!File.Exists(f)) continue;
            string text;
            try { text = ReadShared(f); } catch { continue; }
            foreach (var a in ExtensionManifest.ParseFirefox(text))
                list.Add(new BrowserExtension
                {
                    BrowserId = b.Id, BrowserName = b.Name, Id = a.Id, Name = a.Name, Version = a.Version, Description = a.Description,
                    Profiles = [profile], Enabled = a.Active, AllSites = a.AllSites, Path = a.Path, ExtensionsPage = b.ExtensionsPage,
                });
        }
        return list;
    }

    /// <summary>Reads a file the browser may hold open, without locking it.</summary>
    static string ReadShared(string path)
    {
        using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        using var r = new StreamReader(fs);
        return r.ReadToEnd();
    }
}

/// <summary>Compares "1.10.2_0" style version folder names numerically.</summary>
public sealed class VersionComparer : IComparer<string?>
{
    public static readonly VersionComparer Instance = new();

    public int Compare(string? x, string? y)
    {
        var a = Parts(x); var b = Parts(y);
        for (int i = 0; i < Math.Max(a.Length, b.Length); i++)
        {
            long ai = i < a.Length ? a[i] : 0, bi = i < b.Length ? b[i] : 0;
            if (ai != bi) return ai.CompareTo(bi);
        }
        return string.CompareOrdinal(x, y);
    }

    static long[] Parts(string? s) =>
        (s ?? "").Split(['.', '_', '-'], StringSplitOptions.RemoveEmptyEntries).Select(p => long.TryParse(p, out var n) ? n : 0).ToArray();
}
