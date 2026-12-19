using CleanAnalog.Core.Paths;

namespace CleanAnalog.Core.Browsers;

public enum BrowserFamily { Chromium, Firefox }

/// <summary>A browser CleanAnalog knows, and where it keeps its profiles on Windows.</summary>
public sealed record BrowserInfo
{
    public required string Id { get; init; }
    public required string Name { get; init; }
    public BrowserFamily Family { get; init; } = BrowserFamily.Chromium;
    /// <summary>Main process name ("chrome.exe").</summary>
    public required string Process { get; init; }
    /// <summary>Chromium: the "User Data" folder. Firefox: the Profiles folder. %VARS% allowed.</summary>
    public required string DataPattern { get; init; }
    /// <summary>Cache root when it lives apart from the profile (Firefox: %LOCALAPPDATA%).</summary>
    public string? CachePattern { get; init; }
    /// <summary>The browser's own extensions page.</summary>
    public string? ExtensionsPage { get; init; }
    /// <summary>Registry key under HKLM/HKCU\SOFTWARE\Policies with ExtensionInstallForcelist.</summary>
    public string? PolicyKey { get; init; }
}

public static class BrowserCatalog
{
    public static readonly IReadOnlyList<BrowserInfo> All =
    [
        new() { Id = "chrome", Name = "Chrome", Process = "chrome.exe", DataPattern = "%LOCALAPPDATA%\\Google\\Chrome\\User Data",
                ExtensionsPage = "chrome://extensions", PolicyKey = "Google\\Chrome" },
        new() { Id = "edge", Name = "Edge", Process = "msedge.exe", DataPattern = "%LOCALAPPDATA%\\Microsoft\\Edge\\User Data",
                ExtensionsPage = "edge://extensions", PolicyKey = "Microsoft\\Edge" },
        new() { Id = "brave", Name = "Brave", Process = "brave.exe", DataPattern = "%LOCALAPPDATA%\\BraveSoftware\\Brave-Browser\\User Data",
                ExtensionsPage = "brave://extensions", PolicyKey = "BraveSoftware\\Brave" },
        new() { Id = "vivaldi", Name = "Vivaldi", Process = "vivaldi.exe", DataPattern = "%LOCALAPPDATA%\\Vivaldi\\User Data",
                ExtensionsPage = "vivaldi://extensions" },
        new() { Id = "opera", Name = "Opera", Process = "opera.exe", DataPattern = "%APPDATA%\\Opera Software\\Opera Stable",
                CachePattern = "%LOCALAPPDATA%\\Opera Software\\Opera Stable", ExtensionsPage = "opera://extensions" },
        new() { Id = "operagx", Name = "Opera GX", Process = "opera.exe", DataPattern = "%APPDATA%\\Opera Software\\Opera GX Stable",
                CachePattern = "%LOCALAPPDATA%\\Opera Software\\Opera GX Stable", ExtensionsPage = "opera://extensions" },
        new() { Id = "firefox", Name = "Firefox", Family = BrowserFamily.Firefox, Process = "firefox.exe",
                DataPattern = "%APPDATA%\\Mozilla\\Firefox\\Profiles", CachePattern = "%LOCALAPPDATA%\\Mozilla\\Firefox\\Profiles",
                ExtensionsPage = "about:addons", PolicyKey = "Mozilla\\Firefox" },
    ];

    public static BrowserInfo? ById(string id) => All.FirstOrDefault(b => b.Id == id);

    /// <summary>
    /// Chromium profile folders: "Default", "Profile 1"... Opera keeps a single profile in the data
    /// folder itself. Firefox: each folder under Profiles.
    /// </summary>
    public static IReadOnlyList<(string Name, string Path)> Profiles(BrowserInfo b, PathEnvironment env)
    {
        var data = env.Expand(b.DataPattern);
        if (data == null || !Directory.Exists(data)) return [];
        if (b.Id is "opera" or "operagx") return [("Default", data)];
        try
        {
            var dirs = new DirectoryInfo(data).EnumerateDirectories().Where(d => (d.Attributes & FileAttributes.ReparsePoint) == 0);
            if (b.Family == BrowserFamily.Firefox)
                return dirs.Select(d => (FirefoxProfileName(d.Name), d.FullName)).ToList();
            return dirs.Where(d => d.Name == "Default" || d.Name.StartsWith("Profile ", StringComparison.Ordinal) || d.Name == "Guest Profile")
                       .Select(d => (d.Name, d.FullName)).ToList();
        }
        catch { return []; }
    }

    /// <summary>"x1y2z3.default-release" → "default-release".</summary>
    public static string FirefoxProfileName(string folder)
    {
        var dot = folder.IndexOf('.');
        return dot >= 0 && dot < folder.Length - 1 ? folder[(dot + 1)..] : folder;
    }

    /// <summary>The matching cache folder of a Firefox profile under %LOCALAPPDATA%.</summary>
    public static string? CacheProfileDir(BrowserInfo b, PathEnvironment env, string profilePath)
    {
        if (b.CachePattern == null) return null;
        var cacheRoot = env.Expand(b.CachePattern);
        if (cacheRoot == null) return null;
        if (b.Family == BrowserFamily.Firefox) return Path.Combine(cacheRoot, Path.GetFileName(profilePath));
        return cacheRoot;
    }
}
