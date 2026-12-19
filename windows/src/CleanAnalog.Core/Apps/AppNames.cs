using System.Text;
using System.Text.RegularExpressions;

namespace CleanAnalog.Core.Apps;

public enum NameMatch { None = 0, Vendor = 1, Token = 2, Exact = 3 }

/// <summary>
/// Name heuristics for tying folders to programs. Windows has no bundle ids, so a folder belongs
/// to a program when its name equals the program's name, install folder, executable or package
/// name (Exact), one significant word of the name (Token), or the publisher (Vendor).
/// </summary>
public static partial class AppNames
{
    /// <summary>Words that are folder names of many programs; never a match on their own.</summary>
    static readonly HashSet<string> Generic = new(StringComparer.OrdinalIgnoreCase)
    {
        "app", "apps", "application", "applications", "data", "cache", "caches", "config", "configs", "log", "logs", "temp", "tmp",
        "update", "updater", "updates", "software", "setup", "install", "installer", "installers", "program", "programs", "files",
        "file", "common", "shared", "tool", "tools", "service", "services", "system", "systems", "inc", "llc", "ltd", "limited",
        "corp", "corporation", "company", "co", "gmbh", "ag", "sa", "srl", "sro", "bv", "the", "and", "for", "of", "edition", "version",
        "free", "pro", "plus", "lite", "x64", "x86", "amd64", "arm64", "bit", "desktop", "client", "player", "studio", "windows",
        "microsoft", "runtime", "driver", "drivers", "support", "plugin", "plugins", "user", "users", "local", "roaming", "settings",
        "default", "packages", "package", "crashdumps", "crashpad", "crashreports", "browser", "helper", "manager", "launcher",
        "host", "agent", "center", "centre", "suite", "online", "web", "media", "video", "audio", "sound", "game", "games", "mobile",
        "device", "devices", "home", "office", "security", "network", "cloud", "sync", "connect", "preview", "beta", "stable",
        "release", "framework", "sdk", "kit", "library", "core", "base", "main", "new", "old", "global", "machine", "store",
        "assistant", "remote", "engine", "server", "cli", "utility", "utilities", "converter", "editor", "viewer", "reader",
        "tech", "technologies", "technology", "labs", "lab", "group", "international", "foundation", "project", "team",
    };

    /// <summary>Top-level folders that belong to Windows or to many programs at once; never leftovers.</summary>
    static readonly HashSet<string> SharedFolders = new(StringComparer.OrdinalIgnoreCase)
    {
        "Microsoft", "Windows", "Packages", "Temp", "Tmp", "CrashDumps", "Programs", "Comms", "ConnectedDevicesPlatform", "D3DSCache",
        "IsolatedStorage", "PeerDistRepub", "Publishers", "VirtualStore", "History", "Microsoft Help", "Adobe", "Google", "Apple",
        "Apple Computer", "Intel", "NVIDIA", "NVIDIA Corporation", "AMD", "ATI", "Package Cache", "Sun", "Oracle", "Java", "Identities",
        "Media Center Programs", "Application Data", "USOShared", "USOPrivate", "SoftwareDistribution", "Windows Defender",
        "WindowsHolographicDevices", "Diagnosis", "Microsoft OneDrive", "OneDrive", "SquirrelTemp", "Downloaded Installations",
        "Installer", "Downloaded Program Files", "fontconfig", "CleanAnalog", "Start Menu", "Desktop", "Documents", "Templates",
        "regid.1991-06.com.microsoft", "ssh", "ProgramData", "Default", "Public", "Mozilla", "Steam", "Package Management",
        "MicrosoftEdge", "Edge", "WinGet", "WindowsApps", "Microsoft_Corporation", "Speech Graphics", "Comms", "PlaceholderTileLogoFolder",
        "Volatile Environment", "Low", "LocalLow", "Local", "Roaming", "assembly", "IconCache.db", "Application Verifier", "dbg",
        "Sysinternals", "PackageManagement", "PowerShell", "WindowsPowerShell", "NuGet", "pip", "npm-cache", ".NET", "dotnet",
        // Developer tool caches: they belong to runtimes that are often installed without their own entry.
        "npm", "pnpm", "pnpm-cache", "Yarn", "Composer", "go", "go-build", "cargo", "rustup", "gradle", "electron", "electron-builder",
        "node-gyp", "Python", "pypa", "virtualenv", "uv", "Deno", "bun", "chocolatey", "scoop", "Docker", "jupyter", "Code Cache",
    };

    static readonly string[] CorporateSuffixes =
    [
        "incorporated", "inc", "llc", "ltd", "limited", "corporation", "corp", "co", "gmbh", "ag", "s.a.", "sa", "s.r.o.", "sro",
        "b.v.", "bv", "srl", "s.r.l.", "pty", "plc", "oy", "ab", "as", "kg", "kk", "company", "software", "technologies", "group",
    ];

    /// <summary>Lower-case letters and digits only.</summary>
    public static string Norm(string? s)
    {
        if (string.IsNullOrEmpty(s)) return "";
        var sb = new StringBuilder(s.Length);
        foreach (var c in s) if (char.IsLetterOrDigit(c)) sb.Append(char.ToLowerInvariant(c));
        return sb.ToString();
    }

    public static IReadOnlyList<string> Words(string s) =>
        WordRx().Matches(s).Select(m => m.Value.ToLowerInvariant()).ToList();

    [GeneratedRegex(@"[\p{L}\p{N}]+")]
    private static partial Regex WordRx();

    [GeneratedRegex(@"\s*[\(\[][^\)\]]*[\)\]]")]
    private static partial Regex ParenRx();

    [GeneratedRegex(@"(\s+[-–]\s+|\s+)v?\d+([\.\-_]\d+)+\w*.*$", RegexOptions.IgnoreCase)]
    private static partial Regex VersionTailRx();

    [GeneratedRegex(@"\s+(\d{1,4}|x64|x86|64-bit|32-bit)$", RegexOptions.IgnoreCase)]
    private static partial Regex TrailingNumberRx();

    /// <summary>"Oracle VirtualBox 7.2.2" → "Oracle VirtualBox", "PuTTY release 0.83 (64-bit)" → "PuTTY release".</summary>
    public static string CoreName(string displayName)
    {
        var s = ParenRx().Replace(displayName, "");
        s = VersionTailRx().Replace(s, "");
        s = TrailingNumberRx().Replace(s.Trim(), "");
        s = s.Trim(' ', '-', '–', ',');
        return s.Length == 0 ? displayName.Trim() : s;
    }

    /// <summary>"JetBrains s.r.o." → "JetBrains", "Spotify AB" → "Spotify".</summary>
    public static string? CleanPublisher(string? publisher)
    {
        if (string.IsNullOrWhiteSpace(publisher)) return null;
        var words = publisher.Replace(",", " ").Split(' ', StringSplitOptions.RemoveEmptyEntries).ToList();
        while (words.Count > 1 && IsSuffix(words[^1])) words.RemoveAt(words.Count - 1);
        var s = string.Join(' ', words).Trim();
        return s.Length == 0 ? null : s;

        static bool IsSuffix(string w)
        {
            var x = w.ToLowerInvariant();
            return CorporateSuffixes.Contains(x) || CorporateSuffixes.Contains(x.TrimEnd('.'));
        }
    }

    public static bool IsGeneric(string word) => Generic.Contains(word) || word.All(char.IsDigit);

    /// <summary>Folders that belong to Windows or to many programs; never offered as leftovers.</summary>
    public static bool IsShared(string folderName)
    {
        if (SharedFolders.Contains(folderName)) return true;
        if (folderName.StartsWith('.') || folderName.StartsWith('~') || folderName.StartsWith('{') || folderName.StartsWith('$')) return true;
        if (folderName.StartsWith("Microsoft", StringComparison.OrdinalIgnoreCase) || folderName.StartsWith("Windows", StringComparison.OrdinalIgnoreCase)) return true;
        if (folderName.Equals("desktop.ini", StringComparison.OrdinalIgnoreCase)) return true;
        var n = Norm(folderName);
        if (n.Length < 3) return true;
        return Generic.Contains(n);
    }

    /// <summary>"SpotifyAB.SpotifyMusic_zpdnekdrzrea0" → "Spotify Music"; "us.zoom.xos" style stays readable.</summary>
    public static string GuessName(string folderName)
    {
        var s = folderName;
        var us = s.IndexOf('_');
        if (us > 0 && s.Length - us == 14) s = s[..us]; // package family name suffix
        var dot = s.LastIndexOf('.');
        if (dot > 0 && dot < s.Length - 1 && !s.Contains(' ')) s = s[(dot + 1)..];
        s = CamelRx().Replace(s, "$1 $2");
        s = s.Replace('-', ' ').Replace('_', ' ').Trim();
        if (s.Length > 0 && char.IsLower(s[0])) s = char.ToUpperInvariant(s[0]) + s[1..];
        return s.Length == 0 ? folderName : s;
    }

    [GeneratedRegex(@"(\p{Ll})(\p{Lu})")]
    private static partial Regex CamelRx();

    /// <summary>True for names shaped like a package family name: "Vendor.App_13charpublisherid".</summary>
    public static bool LooksLikePackageFamily(string name)
    {
        var us = name.LastIndexOf('_');
        if (us <= 0 || name.Length - us - 1 != 13) return false;
        return name[(us + 1)..].All(c => char.IsAsciiLetterLower(c) || char.IsAsciiDigit(c));
    }
}

/// <summary>Everything that ties folders to one installed program.</summary>
public sealed class AppKeys
{
    public InstalledApp App { get; }
    public IReadOnlySet<string> Exact { get; }
    public IReadOnlySet<string> Tokens { get; }
    public string? Vendor { get; }

    public AppKeys(InstalledApp app, IEnumerable<string>? exeNames = null)
    {
        App = app;
        var exact = new HashSet<string>(StringComparer.Ordinal);
        void AddExact(string? s) { var n = AppNames.Norm(s); if (n.Length >= 3 && !AppNames.IsGeneric(n)) exact.Add(n); }
        var core = AppNames.CoreName(app.Name);
        AddExact(app.Name);
        AddExact(core);
        // "Microsoft Visual Studio Code" is often kept as "Visual Studio Code"; "Mozilla Firefox" as "Firefox".
        var pubWord = AppNames.CleanPublisher(app.Publisher)?.Split(' ')[0];
        if (pubWord is { Length: >= 3 } && core.StartsWith(pubWord + " ", StringComparison.OrdinalIgnoreCase))
            AddExact(core[(pubWord.Length + 1)..]);
        if (app.InstallLocation is { } loc && !IsBroad(loc))
        {
            AddExact(Path.GetFileName(loc.TrimEnd('\\')));
        }
        if (app.MainExecutable is { } exe) AddExact(Path.GetFileNameWithoutExtension(exe));
        foreach (var e in exeNames ?? []) AddExact(Path.GetFileNameWithoutExtension(e));
        if (app.PackageFamilyName is { } pfn)
        {
            exact.Add(AppNames.Norm(pfn));
            var name = pfn.Split('_')[0];
            AddExact(name);
            foreach (var part in name.Split('.')) AddExact(part);
        }
        Exact = exact;

        var tokens = new HashSet<string>(StringComparer.Ordinal);
        var words = AppNames.Words(core);
        for (int i = 0; i < words.Count; i++)
        {
            var w = words[i];
            if (AppNames.IsGeneric(w)) continue;
            if (w.Length >= 4 || (i == 0 && w.Length == 3)) tokens.Add(w);
        }
        Tokens = tokens;

        var pub = AppNames.CleanPublisher(app.Publisher);
        var v = AppNames.Norm(pub);
        Vendor = v.Length >= 3 && !AppNames.IsGeneric(v) ? v : null;
    }

    static bool IsBroad(string loc)
    {
        var name = Path.GetFileName(loc.TrimEnd('\\'));
        return loc.TrimEnd('\\').Length <= 3 || AppNames.IsShared(name) || name.StartsWith("Program Files", StringComparison.OrdinalIgnoreCase);
    }

    public NameMatch Match(string folderName)
    {
        var n = AppNames.Norm(folderName);
        if (n.Length < 3) return NameMatch.None;
        if (Exact.Contains(n)) return NameMatch.Exact;
        if (Tokens.Contains(n)) return NameMatch.Token;
        if (Vendor != null && n == Vendor) return NameMatch.Vendor;
        // "Vivaldi" folder for "Vivaldi Technologies" style publishers.
        if (Vendor != null && Vendor.StartsWith(n, StringComparison.Ordinal) && n.Length >= 5) return NameMatch.Vendor;
        return NameMatch.None;
    }

    /// <summary>True when the install folder, main exe or uninstaller sits inside <paramref name="folder"/>.</summary>
    public bool LivesIn(string folder)
    {
        bool In(string? p) => p != null && Paths.PathUtil.IsSameOrInside(p, folder);
        return In(App.InstallLocation) || In(App.MainExecutable)
               || In(CommandLine.Split(App.UninstallString)?.FileName) || In(CommandLine.Split(App.QuietUninstallString)?.FileName);
    }
}
