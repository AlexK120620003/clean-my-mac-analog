using CleanAnalog.Core.Apps;

namespace CleanAnalog.Core.Updates;

public enum UpdateSource { Winget, Store, Chocolatey, Scoop }

/// <summary>One newer version of an installed program.</summary>
public sealed record AppUpdate
{
    public required string Name { get; init; }
    /// <summary>Package id for the source (winget id, Store product id, choco or scoop name).</summary>
    public required string Id { get; init; }
    public string? CurrentVersion { get; init; }
    public required string AvailableVersion { get; init; }
    public UpdateSource Source { get; init; }
    /// <summary>winget source name ("winget", "msstore").</summary>
    public string? SourceName { get; init; }
    /// <summary>winget lists it only for explicit upgrades (pinned or excluded from --all).</summary>
    public bool Explicit { get; init; }
    /// <summary>The id was cut short by the tool ("Microsoft.VisualStudio.…"), so it cannot be passed back.</summary>
    public bool IdTruncated => Id.EndsWith('…') || Id.EndsWith("...", StringComparison.Ordinal);
    public bool Pinned { get; init; }

    public string SourceLabel => Source switch
    {
        UpdateSource.Store => "Microsoft Store",
        UpdateSource.Chocolatey => "Chocolatey",
        UpdateSource.Scoop => "Scoop",
        _ => "winget",
    };
}

/// <summary>Parses `winget upgrade` in any locale: columns are taken by position, not by header text.</summary>
public static class WingetParser
{
    /// <summary>winget exit codes that only mean "nothing to upgrade".</summary>
    public static readonly int[] NothingToDoCodes = [unchecked((int)0x8A15002B), unchecked((int)0x8A150014), unchecked((int)0x8A150011)];

    public static IReadOnlyList<AppUpdate> ParseUpgrade(string output)
    {
        var list = new List<AppUpdate>();
        var tables = CliTable.Parse(output);
        for (int t = 0; t < tables.Count; t++)
        {
            var table = tables[t];
            int cols = table.Headers.Count;
            if (cols < 4) continue;
            for (int r = 0; r < table.Rows.Count; r++)
            {
                var cells = table.Rows[r];
                string name = cells[0], id = cells[1], version = cells[2], available = cells[3];
                string? source = cols >= 5 ? cells[4] : null;
                if (!LooksLikeId(id) || available.Length == 0 || available.Contains(' '))
                {
                    // Columns did not line up (unusual characters in a name): read from the right.
                    var parsed = FromTokens(table.RawRows[r], cols >= 5);
                    if (parsed == null) continue;
                    (name, id, version, available, source) = parsed.Value;
                }
                if (!LooksLikeId(id)) continue;
                list.Add(new AppUpdate
                {
                    Name = name.Length > 0 ? name : id,
                    Id = id,
                    CurrentVersion = version.Length > 0 ? version : null,
                    AvailableVersion = available,
                    SourceName = string.IsNullOrEmpty(source) ? null : source,
                    Source = string.Equals(source, "msstore", StringComparison.OrdinalIgnoreCase) ? UpdateSource.Store : UpdateSource.Winget,
                    Explicit = t > 0,
                });
            }
        }
        return list;
    }

    static bool LooksLikeId(string id) => id.Length >= 2 && !id.Contains(' ') && id.Any(char.IsLetterOrDigit);

    static (string, string, string, string, string?)? FromTokens(string row, bool hasSource)
    {
        var tok = row.Split(' ', StringSplitOptions.RemoveEmptyEntries).ToList();
        int need = hasSource ? 5 : 4;
        if (tok.Count < need) return null;
        string? source = hasSource ? tok[^1] : null;
        if (hasSource) tok.RemoveAt(tok.Count - 1);
        var available = tok[^1]; tok.RemoveAt(tok.Count - 1);
        var version = tok[^1]; tok.RemoveAt(tok.Count - 1);
        if (tok.Count > 1 && tok[^1] is "<" or ">") { version = tok[^1] + " " + version; tok.RemoveAt(tok.Count - 1); }
        if (tok.Count < 2) return null;
        var id = tok[^1]; tok.RemoveAt(tok.Count - 1);
        return (string.Join(' ', tok), id, version, available, source);
    }

    /// <summary>winget wants the source terms accepted before it can list (first run on a PC).</summary>
    public static bool NeedsAgreement(string output) =>
        output.Contains("agreement", StringComparison.OrdinalIgnoreCase) && !CliTable.Parse(output).Any();
}

/// <summary>`choco outdated --limit-output`: name|current|available|pinned.</summary>
public static class ChocoParser
{
    public static IReadOnlyList<AppUpdate> ParseOutdated(string output)
    {
        var list = new List<AppUpdate>();
        foreach (var line in CliTable.CleanLines(output))
        {
            var parts = line.Split('|');
            if (parts.Length < 3) continue;
            var (name, current, available) = (parts[0].Trim(), parts[1].Trim(), parts[2].Trim());
            if (name.Length == 0 || available.Length == 0 || name.Contains(' ')) continue;
            if (string.Equals(current, available, StringComparison.OrdinalIgnoreCase)) continue;
            list.Add(new AppUpdate
            {
                Name = name, Id = name, CurrentVersion = current, AvailableVersion = available, Source = UpdateSource.Chocolatey,
                Pinned = parts.Length > 3 && parts[3].Trim().Equals("true", StringComparison.OrdinalIgnoreCase),
            });
        }
        return list;
    }
}

/// <summary>`scoop status`: a PowerShell table (Name, Installed Version, Latest Version, ...).</summary>
public static class ScoopParser
{
    public static IReadOnlyList<AppUpdate> ParseStatus(string output)
    {
        var list = new List<AppUpdate>();
        foreach (var table in CliTable.Parse(output))
        {
            if (table.Headers.Count < 3) continue;
            foreach (var cells in table.Rows)
            {
                var (name, current, latest) = (cells[0], cells[1], cells[2]);
                if (name.Length == 0 || latest.Length == 0 || name.Contains(' ')) continue;
                if (string.Equals(current, latest, StringComparison.OrdinalIgnoreCase)) continue;
                list.Add(new AppUpdate { Name = name, Id = name, CurrentVersion = current.Length > 0 ? current : null, AvailableVersion = latest, Source = UpdateSource.Scoop });
            }
        }
        return list;
    }
}

/// <summary>What runs when the user clicks Update. Ids come from tool output, so they are checked first.</summary>
public static class UpdateCommands
{
    public static bool IsSafeId(string id) =>
        id.Length is > 0 and < 200 && !id.StartsWith('-') && id.All(c => char.IsLetterOrDigit(c) || c is '.' or '-' or '_' or '+' or '@' or '/');

    /// <summary>The command line, or null when the update has to be done elsewhere (Store page, admin terminal).</summary>
    public static CommandParts? For(AppUpdate u) => u.Source switch
    {
        UpdateSource.Winget when IsSafeId(u.Id) && !u.IdTruncated =>
            new CommandParts("winget", $"upgrade --id {u.Id} --exact" + (u.SourceName is { } s && IsSafeId(s) ? $" --source {s}" : "")),
        UpdateSource.Scoop when IsSafeId(u.Id) => new CommandParts("scoop", $"update {u.Id}"),
        _ => null,
    };

    /// <summary>Text for "Copy command" (choco needs an administrator terminal).</summary>
    public static string? CopyText(AppUpdate u) => u.Source switch
    {
        UpdateSource.Chocolatey when IsSafeId(u.Id) => $"choco upgrade {u.Id} -y",
        _ => For(u)?.Display,
    };

    public static string? StorePage(AppUpdate u) =>
        u.Source == UpdateSource.Store && IsSafeId(u.Id) ? $"ms-windows-store://pdp/?productid={u.Id}" : null;
}
