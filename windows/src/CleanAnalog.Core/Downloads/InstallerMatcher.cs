using System.Text;

namespace CleanAnalog.Core.Downloads;

/// <summary>A program from the registry's Uninstall keys (or a fake list in tests and demo).</summary>
public sealed record InstalledProgram(string Name, string? Version = null, string? Publisher = null);

/// <summary>An installer's version next to the installed program's.</summary>
public enum InstallerVersion { NoVersion, Unknown, Older, Same, Newer }

public interface IInstalledPrograms
{
    IReadOnlyList<InstalledProgram> List();
}

public sealed class StaticInstalledPrograms(params InstalledProgram[] programs) : IInstalledPrograms
{
    public IReadOnlyList<InstalledProgram> List() => programs;
}

/// <summary>
/// Matches an installer file name to an installed program: "SlackSetup-4.41.105-x64.exe" → Slack,
/// "VSCodeUserSetup-x64-1.95.exe" → Visual Studio Code. Conservative: a wrong "already installed"
/// would invite deleting an installer the user still needs, so only clear name matches count.
/// </summary>
public static class InstallerMatcher
{
    public static readonly IReadOnlySet<string> InstallerExtensions =
        new HashSet<string>(StringComparer.OrdinalIgnoreCase) { ".exe", ".msi", ".msix", ".msixbundle", ".appx", ".appxbundle", ".iso" };

    /// <summary>Words that follow the app name in installer names and never belong to it.</summary>
    static readonly HashSet<string> Noise = new(StringComparer.OrdinalIgnoreCase)
    {
        "win", "win32", "win64", "windows", "x64", "x86", "amd64", "arm64", "aarch64", "ia32", "64bit", "32bit", "x86_64",
        "installer", "install", "setup", "usersetup", "systemsetup", "latest", "release", "stable", "beta", "full", "offline",
        "online", "web", "signed", "portable", "msi", "en", "us", "en-us", "lite",
    };

    /// <summary>Prefixes/suffixes glued to the app name: "SlackSetup", "ZoomInstallerFull", "DockerDesktopInstaller".</summary>
    static readonly string[] GluedNoise = ["usersetup", "systemsetup", "installerfull", "installer", "setup", "install", "x64", "win64", "win32"];

    /// <summary>Common short names in installer files for programs whose registry name differs.</summary>
    static readonly Dictionary<string, string> Aliases = new(StringComparer.OrdinalIgnoreCase)
    {
        ["vscode"] = "visualstudiocode",
        ["vscodeuser"] = "visualstudiocode",
        ["code"] = "visualstudiocode",
        ["chrome"] = "googlechrome",
        ["chromesetup"] = "googlechrome",
        ["googlechromestandaloneenterprise"] = "googlechrome",
        ["firefox"] = "mozillafirefox",
        ["7z"] = "7zip",
        ["npp"] = "notepad",
        ["steam"] = "steam",
        ["discord"] = "discord",
        ["teams"] = "microsoftteams",
        ["obs"] = "obsstudio",
        ["vlc"] = "vlcmediaplayer",
    };

    public static bool IsInstallerExtension(string fileName) => InstallerExtensions.Contains(Path.GetExtension(fileName));

    /// <summary>Lowercase letters and digits of the app-name part: stops at the first version-like or platform word.</summary>
    public static string BaseName(string fileName)
    {
        var name = Path.GetFileNameWithoutExtension(fileName);
        var words = name.Split([' ', '-', '_', '.', '(', ')', '[', ']', '+'], StringSplitOptions.RemoveEmptyEntries);
        var kept = new List<string>();
        foreach (var word in words)
        {
            var w = word.ToLowerInvariant();
            // "7z2408": a name that starts with a digit keeps its letters, drops the version digits after them.
            if (kept.Count == 0 && char.IsDigit(w[0]) && w.Any(char.IsLetter))
            {
                var end = w.Length;
                while (end > 0 && char.IsDigit(w[end - 1])) end--;
                kept.Add(w[..end]);
                break;
            }
            if (Noise.Contains(w) || char.IsDigit(w[0]) || (w.Length > 1 && w[0] == 'v' && char.IsDigit(w[1]))) break;
            kept.Add(w);
        }
        var joined = Normalize(string.Concat(kept));
        // "SlackSetup" → "slack"; "DockerDesktopInstaller" → "dockerdesktop".
        foreach (var g in GluedNoise)
        {
            if (joined.Length > g.Length + 2 && joined.EndsWith(g, StringComparison.Ordinal)) { joined = joined[..^g.Length]; break; }
        }
        if (Aliases.TryGetValue(joined, out var alias)) joined = alias;
        return joined;
    }

    public static string Normalize(string s)
    {
        var sb = new StringBuilder(s.Length);
        foreach (var c in s.ToLowerInvariant()) if (c is >= 'a' and <= 'z' or >= '0' and <= '9') sb.Append(c);
        return sb.ToString();
    }

    /// <summary>Registry names carry versions and editions: "Zoom Workplace (64-bit)", "7-Zip 24.08 (x64)".</summary>
    public static string ProgramKey(string displayName)
    {
        var words = displayName.Split([' ', '-', '_', '.', '(', ')', '[', ']', '+', ','], StringSplitOptions.RemoveEmptyEntries);
        var kept = new List<string>();
        foreach (var word in words)
        {
            var w = word.ToLowerInvariant();
            if (kept.Count > 0 && (char.IsDigit(w[0]) || Noise.Contains(w) || w is "bit" or "64" or "32")) break;
            kept.Add(w);
        }
        return Normalize(string.Concat(kept));
    }

    public static InstalledProgram? Match(string fileName, IReadOnlyList<InstalledProgram> programs)
    {
        var b = BaseName(fileName);
        if (b.Length < 3) return null;
        (InstalledProgram P, int Score)? best = null;
        foreach (var p in programs)
        {
            var key = ProgramKey(p.Name);
            var candidates = new[] { key, Normalize(p.Name), key.StartsWith("microsoft", StringComparison.Ordinal) ? key[9..] : key }.Distinct();
            foreach (var n in candidates)
            {
                if (n.Length < 3) continue;
                int score;
                if (n == b) score = 3;
                else if (b.StartsWith(n, StringComparison.Ordinal) && n.Length >= 4 && b.Length - n.Length <= 8) score = 2;
                else if (n.StartsWith(b, StringComparison.Ordinal) && b.Length >= 4 && n.Length - b.Length <= 9) score = 1;
                else continue;
                if (score > (best?.Score ?? 0)) best = (p, score);
            }
        }
        return best?.P;
    }

    /// <summary>
    /// "1.95.3", "24.08", "v2", "1.96.0.1", "6.2.11 (52434)" → their numbers; null for anything that is
    /// not clearly a version ("1.0rc1", "24H2", "", junk).
    /// </summary>
    public static IReadOnlyList<long>? ParseVersion(string? s)
    {
        if (string.IsNullOrWhiteSpace(s)) return null;
        var t = s.Trim();
        if (t.Length > 1 && t[0] is 'v' or 'V' && char.IsAsciiDigit(t[1])) t = t[1..];
        var parts = new List<long>();
        int i = 0;
        while (true)
        {
            int start = i;
            while (i < t.Length && char.IsAsciiDigit(t[i])) i++;
            if (i == start || i - start > 9) return null;
            parts.Add(long.Parse(t.AsSpan(start, i - start)));
            if (i < t.Length && t[i] == '.' && i + 1 < t.Length && char.IsAsciiDigit(t[i + 1]) && parts.Count < 6) { i++; continue; }
            break;
        }
        // What follows must not run on into letters or digits ("1.0rc1", "24H2"): " (x64)", "-beta" are fine.
        if (i < t.Length && (char.IsLetterOrDigit(t[i]) || t[i] == '.')) return null;
        return parts;
    }

    /// <summary>Compares two parsed versions, missing parts as 0 ("1.96" = "1.96.0").</summary>
    public static int CompareVersions(IReadOnlyList<long> a, IReadOnlyList<long> b)
    {
        for (int i = 0; i < Math.Max(a.Count, b.Count); i++)
        {
            var x = i < a.Count ? a[i] : 0;
            var y = i < b.Count ? b[i] : 0;
            if (x != y) return x.CompareTo(y);
        }
        return 0;
    }

    /// <summary>
    /// The version in an installer's file name: the first word after the name that starts with a digit
    /// or "v" and a digit ("VSCodeUserSetup-x64-1.96.0.exe" → "1.96.0"). Null when the name has none;
    /// <paramref name="readable"/> is false when it has one that is not clearly a version.
    /// </summary>
    public static string? FileVersion(string fileName, out bool readable)
    {
        readable = true;
        var words = Path.GetFileNameWithoutExtension(fileName).Split([' ', '-', '_', '(', ')', '[', ']', '+'], StringSplitOptions.RemoveEmptyEntries);
        foreach (var w in words.Skip(1))
        {
            if (Noise.Contains(w)) continue;
            bool looks = char.IsAsciiDigit(w[0]) || (w.Length > 1 && w[0] is 'v' or 'V' && char.IsAsciiDigit(w[1]));
            if (!looks) continue;
            readable = ParseVersion(w) != null;
            return w;
        }
        return null;
    }

    /// <summary>
    /// How an installer's version stands to the installed one. <see cref="InstallerVersion.NoVersion"/>:
    /// its name carries none; <see cref="InstallerVersion.Unknown"/>: one of the two cannot be read.
    /// </summary>
    public static InstallerVersion CompareToInstalled(string fileName, string? installedVersion)
    {
        var fv = FileVersion(fileName, out var readable);
        if (fv == null) return InstallerVersion.NoVersion;
        if (!readable || ParseVersion(fv) is not { } a || ParseVersion(installedVersion) is not { } b) return InstallerVersion.Unknown;
        var c = CompareVersions(a, b);
        return c > 0 ? InstallerVersion.Newer : c == 0 ? InstallerVersion.Same : InstallerVersion.Older;
    }

    /// <summary>A .zip counts as an installer when it carries a setup program or package at its top levels.</summary>
    public static bool ZipLooksLikeInstaller(IEnumerable<string> entryNames) =>
        entryNames.Take(400).Any(e =>
        {
            var parts = e.Replace('\\', '/').Split('/', StringSplitOptions.RemoveEmptyEntries);
            if (parts.Length == 0 || parts.Length > 2) return false;
            var n = parts[^1].ToLowerInvariant();
            return n.EndsWith(".msi") || n.EndsWith(".msix") ||
                   (n.EndsWith(".exe") && (n.Contains("setup") || n.Contains("install")));
        });
}
