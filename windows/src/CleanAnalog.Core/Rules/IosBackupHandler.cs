using System.Xml.Linq;
using CleanAnalog.Core.FileSystem;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Paths;

namespace CleanAnalog.Core.Rules;

/// <summary>Shows iOS backups by device name and date (from Info.plist) instead of a hash folder.</summary>
public sealed class IosBackupHandler(DirectorySizer sizer) : ISpecialRuleHandler
{
    public string Special => "ios-backup";

    public IEnumerable<ScanItem> Scan(CleanupRule rule, PathEnvironment env, CancellationToken ct)
    {
        foreach (var pattern in rule.Paths)
        {
            var expanded = env.Expand(pattern);
            if (expanded == null) continue;
            var root = Path.GetDirectoryName(expanded)!;
            if (!Directory.Exists(root)) continue;
            IEnumerable<string> dirs;
            try { dirs = Directory.EnumerateDirectories(root).ToList(); } catch { continue; }
            foreach (var dir in dirs)
            {
                ct.ThrowIfCancellationRequested();
                var size = sizer.Measure(dir, ct);
                if (size.Bytes <= 0) continue;
                var (name, date) = ReadInfo(Path.Combine(dir, "Info.plist"));
                yield return new ScanItem
                {
                    Path = dir,
                    Name = name ?? Path.GetFileName(dir),
                    SizeBytes = size.Bytes,
                    IsDirectory = true,
                    ModuleId = rule.Module,
                    CategoryId = rule.Id,
                    Risk = rule.Risk,
                    Reason = L.T(rule.Reason),
                    Mode = rule.Mode,
                    LastUsed = date ?? new DateTimeOffset(size.NewestWriteUtc, TimeSpan.Zero),
                    Root = root,
                    Detail = date is { } d ? L.F("Backed up {0:d MMM yyyy}", d) : env.Pretty(dir),
                };
            }
        }
    }

    /// <summary>Reads "Device Name" and "Last Backup Date" from an XML plist. Binary plists give nulls.</summary>
    public static (string? Name, DateTimeOffset? Date) ReadInfo(string plistPath)
    {
        try
        {
            if (!File.Exists(plistPath)) return (null, null);
            var doc = XDocument.Load(plistPath);
            var dict = doc.Root?.Element("dict");
            if (dict == null) return (null, null);
            string? name = null; DateTimeOffset? date = null;
            var els = dict.Elements().ToList();
            for (int i = 0; i + 1 < els.Count; i++)
            {
                if (els[i].Name != "key") continue;
                var key = els[i].Value;
                var val = els[i + 1];
                if (key == "Device Name" && val.Name == "string") name = val.Value;
                if (key == "Last Backup Date" && val.Name == "date" && DateTimeOffset.TryParse(val.Value, out var d)) date = d;
            }
            return (name, date);
        }
        catch { return (null, null); }
    }
}
