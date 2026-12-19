using System.Text.Json;
using System.Text.Json.Nodes;
using CleanAnalog.Core.Paths;

namespace CleanAnalog.Core.Settings;

/// <summary>
/// Three-way merge of two versions of settings.json that started from the same file, so two CleanAnalog
/// processes never undo each other's changes. Per setting (and per entry inside objects such as the
/// schedule, notifications and module state): what "mine" changed wins, everything else comes from "theirs".
/// Lists (exclusions) count as one value.
/// </summary>
public static class SettingsMerge
{
    /// <summary>Returns the merged settings, serialized the way <see cref="SettingsStore"/> writes them.</summary>
    public static string Merge(string baseJson, string mineJson, string theirsJson)
    {
        var mine = Parse(mineJson);
        var theirs = Parse(theirsJson);
        if (mine == null) return Normalize(theirsJson);
        if (theirs == null) return Normalize(mineJson);
        var merged = MergeObject(Parse(baseJson), mine, theirs);
        var settings = merged.Deserialize<AppSettings>(SettingsStore.Options) ?? new AppSettings();
        return SettingsStore.Serialize(settings);
    }

    static string Normalize(string json) => SettingsStore.TryParse(json) is { } s ? SettingsStore.Serialize(s) : json;

    static JsonObject? Parse(string json)
    {
        try { return JsonNode.Parse(json) as JsonObject; }
        catch { return null; }
    }

    static JsonObject MergeObject(JsonObject? b, JsonObject m, JsonObject t)
    {
        var result = new JsonObject();
        var keys = m.Select(p => p.Key).Concat(t.Select(p => p.Key)).Concat(b?.Select(p => p.Key) ?? []).Distinct(StringComparer.Ordinal);
        foreach (var key in keys)
        {
            JsonNode? bv = null, mv = null, tv = null;
            bool inBase = b != null && b.TryGetPropertyValue(key, out bv);
            bool inMine = m.TryGetPropertyValue(key, out mv);
            bool inTheirs = t.TryGetPropertyValue(key, out tv);

            if (mv is JsonObject mo && tv is JsonObject to)
            {
                result[key] = MergeObject(bv as JsonObject, mo, to);
                continue;
            }
            bool mineChanged = inMine != inBase || (inMine && !JsonNode.DeepEquals(bv, mv));
            if (mineChanged) { if (inMine) result[key] = mv?.DeepClone(); }
            else if (inTheirs) result[key] = tv?.DeepClone();
        }
        return result;
    }
}

/// <summary>Settings > Exclusions as a check, for results already on screen.</summary>
public static class ExclusionList
{
    /// <summary>True when the path is one of the excluded folders or inside one.</summary>
    public static bool Contains(IEnumerable<string> exclusions, string path)
    {
        if (string.IsNullOrWhiteSpace(path)) return false;
        foreach (var e in exclusions)
            if (!string.IsNullOrWhiteSpace(e) && PathUtil.IsSameOrInside(PathUtil.Normalize(path), PathUtil.Normalize(e))) return true;
        return false;
    }

    /// <summary>A stable key for "did the exclusions change".</summary>
    public static string Signature(IEnumerable<string> exclusions) =>
        string.Join("|", exclusions.Select(e => PathUtil.Normalize(e).ToLowerInvariant()).OrderBy(e => e, StringComparer.Ordinal));
}
