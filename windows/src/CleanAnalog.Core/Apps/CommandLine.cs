using System.Text.RegularExpressions;

namespace CleanAnalog.Core.Apps;

/// <summary>A command line split into the program and the rest.</summary>
public sealed record CommandParts(string FileName, string Arguments)
{
    public string Display => (FileName.Contains(' ') ? $"\"{FileName}\"" : FileName) + (Arguments.Length > 0 ? " " + Arguments : "");
}

/// <summary>
/// Splits command lines as Windows stores them in Uninstall and Run keys: quoted paths,
/// unquoted paths with spaces ("C:\Program Files\App\unins000.exe /S"), bare program names.
/// </summary>
public static partial class CommandLine
{
    static readonly string[] ProgramExtensions = [".exe", ".com", ".bat", ".cmd", ".msc", ".lnk", ".vbs", ".ps1", ".scr"];

    public static CommandParts? Split(string? command)
    {
        if (string.IsNullOrWhiteSpace(command)) return null;
        var c = command.Trim();
        if (c.StartsWith('"'))
        {
            var end = c.IndexOf('"', 1);
            if (end < 0) return new CommandParts(c.Trim('"'), "");
            return new CommandParts(c[1..end], c[(end + 1)..].Trim());
        }
        // Unquoted: the earliest program extension that ends a word.
        int best = -1, bestLen = 0;
        foreach (var ext in ProgramExtensions)
        {
            int from = 0;
            while (true)
            {
                var i = c.IndexOf(ext, from, StringComparison.OrdinalIgnoreCase);
                if (i < 0) break;
                var after = i + ext.Length;
                if (after == c.Length || c[after] == ' ' || c[after] == ',' || c[after] == '\t')
                {
                    if (best < 0 || i < best) { best = i; bestLen = ext.Length; }
                    break;
                }
                from = i + 1;
            }
        }
        if (best >= 0)
        {
            var end = best + bestLen;
            return new CommandParts(c[..end], c[end..].TrimStart(',', ' ', '\t'));
        }
        var space = c.IndexOf(' ');
        return space < 0 ? new CommandParts(c, "") : new CommandParts(c[..space], c[(space + 1)..].Trim());
    }

    public static bool IsMsiExec(string fileName)
    {
        var n = Path.GetFileName(fileName.Trim('"'));
        return n.Equals("msiexec.exe", StringComparison.OrdinalIgnoreCase) || n.Equals("msiexec", StringComparison.OrdinalIgnoreCase);
    }

    [GeneratedRegex(@"\{[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\}")]
    private static partial Regex GuidRx();

    public static string? FindGuid(string? text) => text == null ? null : GuidRx().Match(text) is { Success: true } m ? m.Value.ToUpperInvariant() : null;

    public static bool IsGuid(string? text) => text != null && GuidRx().Match(text) is { Success: true } m && m.Length == text.Trim().Length;

    /// <summary>"C:\App\app.exe,0" → "C:\App\app.exe" (DisplayIcon values carry an icon index).</summary>
    public static (string Path, int Index) SplitIcon(string displayIcon)
    {
        var s = displayIcon.Trim();
        int index = 0;
        var comma = s.LastIndexOf(',');
        if (comma > 0 && int.TryParse(s[(comma + 1)..].Trim(), out var n)) { index = n; s = s[..comma]; }
        return (s.Trim().Trim('"'), index);
    }
}

public static class FileProbe
{
    /// <summary>True / false when known; null when the path cannot be looked at (WindowsApps, no access).</summary>
    public static bool? Exists(string path)
    {
        try
        {
            File.GetAttributes(path);
            return true;
        }
        catch (FileNotFoundException) { return false; }
        catch (DirectoryNotFoundException) { return false; }
        catch { return null; }
    }
}
