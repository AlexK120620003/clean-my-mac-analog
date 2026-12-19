namespace CleanAnalog.Core.Downloads;

/// <summary>
/// The NTFS "Zone.Identifier" stream browsers and mail apps write on downloaded files
/// (Mark of the Web). It is the Windows counterpart of kMDItemWhereFroms + com.apple.quarantine.
/// <code>
/// [ZoneTransfer]
/// ZoneId=3
/// ReferrerUrl=https://github.com/owner/repo/releases
/// HostUrl=https://objects.githubusercontent.com/...
/// </code>
/// </summary>
public sealed record ZoneIdentifier(int? ZoneId, string? HostUrl, string? ReferrerUrl, string? LastWriterPackageFamilyName, string? AppZoneId = null)
{
    /// <summary>Parses the stream text. Unknown keys are ignored; returns null when nothing useful is there.</summary>
    public static ZoneIdentifier? Parse(string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return null;
        int? zone = null;
        string? host = null, referrer = null, writer = null, appZone = null;
        foreach (var raw in text.Split('\n'))
        {
            var line = raw.Trim().TrimStart('\uFEFF');
            if (line.Length == 0 || line.StartsWith('[') || line.StartsWith(';')) continue;
            var eq = line.IndexOf('=');
            if (eq <= 0) continue;
            var key = line[..eq].Trim();
            var value = line[(eq + 1)..].Trim();
            if (value.Length == 0) continue;
            switch (key.ToLowerInvariant())
            {
                case "zoneid": if (int.TryParse(value, out var z)) zone = z; break;
                case "hosturl": host = value; break;
                case "referrerurl": referrer = value; break;
                case "lastwriterpackagefamilyname": writer = value; break;
                case "appzoneid": appZone = value; break;
            }
        }
        if (zone == null && host == null && referrer == null && writer == null) return null;
        return new ZoneIdentifier(zone, host, referrer, writer, appZone);
    }

    /// <summary>Download URL first, then the page it was linked from (same order as on the Mac).</summary>
    public IReadOnlyList<string> WhereFroms => new[] { HostUrl, ReferrerUrl }.Where(s => !string.IsNullOrEmpty(s)).Select(s => s!).ToList();

    /// <summary>"Internet", "Local intranet"... from ZoneId.</summary>
    public string? ZoneName => ZoneId switch
    {
        0 => "This computer",
        1 => "Local intranet",
        2 => "Trusted sites",
        3 => "Internet",
        4 => "Restricted sites",
        _ => null,
    };

    /// <summary>
    /// The app that saved the file, from LastWriterPackageFamilyName ("Microsoft.OutlookForWindows_8wekyb3d8bbwe" → "Outlook").
    /// </summary>
    public string? SavingApp => DownloadSource.AppFromPackageFamily(LastWriterPackageFamilyName);
}

/// <summary>Reads the Zone.Identifier stream of a file. Windows: "path:Zone.Identifier"; tests: a table.</summary>
public interface IZoneIdentifierReader
{
    ZoneIdentifier? Read(string path);
}

public sealed class StaticZoneReader(IReadOnlyDictionary<string, string> textByPath) : IZoneIdentifierReader
{
    public ZoneIdentifier? Read(string path) => textByPath.TryGetValue(path, out var t) ? ZoneIdentifier.Parse(t) : null;
}

public static class DownloadSource
{
    /// <summary>
    /// "https://objects.githubusercontent.com/..." → "githubusercontent.com"; "www." is dropped.
    /// The first entry is the file URL, the second the referring page; a referrer on a real site
    /// says more than a CDN host, so it wins when the first is a CDN.
    /// </summary>
    public static string? Host(IReadOnlyList<string> whereFroms)
    {
        var hosts = whereFroms.Select(HostOf).Where(h => h != null).Select(h => h!).ToList();
        if (hosts.Count == 0) return null;
        if (hosts.Count > 1 && IsCdn(hosts[0])) return hosts[1];
        return hosts[0];
    }

    public static string? HostOf(string s)
    {
        if (!Uri.TryCreate(s, UriKind.Absolute, out var uri)) return null;
        var scheme = uri.Scheme.ToLowerInvariant();
        if (scheme is not ("http" or "https" or "ftp")) return null;
        var host = uri.Host.ToLowerInvariant();
        if (host.Length == 0) return null;
        if (host.StartsWith("www.", StringComparison.Ordinal)) host = host[4..];
        return host;
    }

    static readonly string[] Cdns =
    [
        "githubusercontent.com", "cloudfront.net", "akamaized.net", "akamaihd.net", "googleusercontent.com", "amazonaws.com",
        "fastly.net", "r2.dev", "azureedge.net", "blob.core.windows.net", "sourceforge.net", "gvt1.com", "msecnd.net", "b-cdn.net", "usercontent.google.com", "prss.microsoft.com", "slack-edge.com",
    ];

    public static bool IsCdn(string host) =>
        Cdns.Any(c => host.EndsWith(c, StringComparison.Ordinal)) || host.StartsWith("cdn.", StringComparison.Ordinal) ||
        host.StartsWith("download.", StringComparison.Ordinal) && host.Contains("cdn", StringComparison.Ordinal);

    static readonly Dictionary<string, string> KnownPackages = new(StringComparer.OrdinalIgnoreCase)
    {
        ["Microsoft.OutlookForWindows"] = "Outlook",
        ["microsoft.windowscommunicationsapps"] = "Mail",
        ["Microsoft.MicrosoftEdge"] = "Edge",
        ["Microsoft.MicrosoftEdge.Stable"] = "Edge",
        ["Microsoft.WindowsTerminal"] = "Terminal",
        ["MicrosoftTeams"] = "Teams",
        ["MSTeams"] = "Teams",
        ["Microsoft.SkypeApp"] = "Skype",
        ["5319275A.WhatsAppDesktop"] = "WhatsApp",
        ["TelegramMessengerLLP.TelegramDesktop"] = "Telegram",
        ["Microsoft.ScreenSketch"] = "Snipping Tool",
        ["Microsoft.Windows.Photos"] = "Photos",
    };

    /// <summary>"TelegramMessengerLLP.TelegramDesktop_t4vj0pshhgkwm" → "Telegram". Unknown packages: the name part after the publisher prefix.</summary>
    public static string? AppFromPackageFamily(string? family)
    {
        if (string.IsNullOrWhiteSpace(family)) return null;
        var name = family.Split('_')[0];
        if (KnownPackages.TryGetValue(name, out var known)) return known;
        var parts = name.Split('.');
        var last = parts[^1];
        return last.Length >= 2 ? last : name;
    }
}
