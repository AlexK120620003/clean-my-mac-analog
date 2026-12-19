using CleanAnalog.Core.Apps;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Services;

namespace CleanAnalog.Core.Updates;

/// <summary>Where the package tools are. Null = not installed.</summary>
public sealed record UpdateTools(string? Winget, string? Choco, string? Scoop, string CmdExe);

/// <summary>How one source went: not installed, checked, or failed (and why).</summary>
public sealed record SourceReport(UpdateSource Source, string Title, bool Installed, bool Checked, int Count, string? Problem);

public sealed record UpdateCheckResult(IReadOnlyList<AppUpdate> Updates, IReadOnlyList<SourceReport> Sources, DateTimeOffset Finished)
{
    public bool AnyProblem => Sources.Any(s => s.Installed && !s.Checked);
    public bool NothingChecked => Sources.All(s => !s.Checked);
}

/// <summary>
/// Asks winget, Chocolatey and Scoop (when installed) for newer versions, in parallel. Only
/// listing commands run here; nothing is updated. A source that fails is reported, never
/// counted as "up to date".
/// </summary>
public sealed class UpdateChecker(ICommandRunner runner, UpdateTools tools)
{
    public async Task<UpdateCheckResult> CheckAsync(IProgress<string>? progress = null, CancellationToken ct = default)
    {
        var tasks = new List<Task<(SourceReport, IReadOnlyList<AppUpdate>)>>
        {
            Winget(progress, ct),
            Choco(progress, ct),
            Scoop(progress, ct),
        };
        var results = await Task.WhenAll(tasks);
        var updates = Merge(results.SelectMany(r => r.Item2));
        return new UpdateCheckResult(updates, results.Select(r => r.Item1).ToList(), DateTimeOffset.Now);
    }

    async Task<(SourceReport, IReadOnlyList<AppUpdate>)> Winget(IProgress<string>? progress, CancellationToken ct)
    {
        if (tools.Winget == null) return (new SourceReport(UpdateSource.Winget, "winget", false, false, 0, null), []);
        progress?.Report(L.T("Asking winget…"));
        var r = await runner.RunAsync(tools.Winget, ["upgrade", "--disable-interactivity"], TimeSpan.FromMinutes(3), ct);
        if (!r.Ok && r.StdOut.Contains("--disable-interactivity", StringComparison.OrdinalIgnoreCase))
            r = await runner.RunAsync(tools.Winget, ["upgrade"], TimeSpan.FromMinutes(3), ct); // older winget
        if (r.ExitCode == -1 && r.StdOut.Length == 0 && !r.TimedOut)
            return (new SourceReport(UpdateSource.Winget, "winget", false, false, 0, null), []);
        if (r.TimedOut) return (new SourceReport(UpdateSource.Winget, "winget", true, false, 0, L.T("winget did not answer in time.")), []);
        var list = WingetParser.ParseUpgrade(r.StdOut);
        if (list.Count == 0 && CliTable.Parse(r.StdOut).Count == 0 && r.ExitCode != 0 && !WingetParser.NothingToDoCodes.Contains(r.ExitCode))
        {
            var why = WingetParser.NeedsAgreement(r.StdOut)
                ? L.T("winget needs its source terms accepted once. Run winget upgrade in a terminal, then check again.")
                : L.F("winget could not list updates (code {0}).", $"0x{r.ExitCode:X8}");
            return (new SourceReport(UpdateSource.Winget, "winget", true, false, 0, why), []);
        }
        return (new SourceReport(UpdateSource.Winget, "winget", true, true, list.Count, null), list);
    }

    async Task<(SourceReport, IReadOnlyList<AppUpdate>)> Choco(IProgress<string>? progress, CancellationToken ct)
    {
        if (tools.Choco == null) return (new SourceReport(UpdateSource.Chocolatey, "Chocolatey", false, false, 0, null), []);
        progress?.Report(L.T("Asking Chocolatey…"));
        var r = await runner.RunAsync(tools.Choco, ["outdated", "--limit-output"], TimeSpan.FromMinutes(3), ct);
        if (!r.Ok && r.StdOut.Length == 0)
            return (new SourceReport(UpdateSource.Chocolatey, "Chocolatey", true, false, 0, L.T(r.TimedOut ? "Chocolatey did not answer in time." : "Chocolatey could not list updates.")), []);
        var list = ChocoParser.ParseOutdated(r.StdOut);
        return (new SourceReport(UpdateSource.Chocolatey, "Chocolatey", true, true, list.Count, null), list);
    }

    async Task<(SourceReport, IReadOnlyList<AppUpdate>)> Scoop(IProgress<string>? progress, CancellationToken ct)
    {
        if (tools.Scoop == null) return (new SourceReport(UpdateSource.Scoop, "Scoop", false, false, 0, null), []);
        progress?.Report(L.T("Asking Scoop…"));
        var r = await runner.RunAsync(tools.CmdExe, ["/d", "/c", tools.Scoop, "status"], TimeSpan.FromMinutes(3), ct);
        if (r.TimedOut || (r.ExitCode != 0 && r.StdOut.Length == 0))
            return (new SourceReport(UpdateSource.Scoop, "Scoop", true, false, 0, L.T(r.TimedOut ? "Scoop did not answer in time." : "Scoop could not list updates.")), []);
        var list = ScoopParser.ParseStatus(r.StdOut);
        return (new SourceReport(UpdateSource.Scoop, "Scoop", true, true, list.Count, null), list);
    }

    /// <summary>
    /// One row per program. A program a package manager installed is updated through it, so its
    /// records stay right: Scoop and Chocolatey win over winget, which sees every program.
    /// </summary>
    public static IReadOnlyList<AppUpdate> Merge(IEnumerable<AppUpdate> all)
    {
        var list = all.ToList();
        var managed = list.Where(u => u.Source is UpdateSource.Scoop or UpdateSource.Chocolatey).ToList();
        var keys = managed.Select(u => AppNames.Norm(u.Id)).ToHashSet();
        var result = new List<AppUpdate>(managed);
        foreach (var u in list.Where(u => u.Source is UpdateSource.Winget or UpdateSource.Store))
        {
            var lastSegment = u.Id.Contains('.') ? u.Id[(u.Id.LastIndexOf('.') + 1)..] : u.Id;
            if (keys.Contains(AppNames.Norm(u.Name)) || keys.Contains(AppNames.Norm(u.Id)) || keys.Contains(AppNames.Norm(lastSegment))) continue;
            result.Add(u);
        }
        return result.GroupBy(u => (u.Source, u.Id.ToLowerInvariant())).Select(g => g.First())
            .OrderBy(u => u.Name, StringComparer.CurrentCultureIgnoreCase).ToList();
    }

    public static string Summary(UpdateCheckResult r)
    {
        if (r.Updates.Count == 0) return L.T(r.AnyProblem ? "Some sources could not be checked." : "Up to date.");
        var parts = r.Updates.GroupBy(u => u.SourceLabel).OrderByDescending(g => g.Count())
            .Select(g => L.F("{0} via {1}", g.Count(), g.Key));
        return string.Join(", ", parts) + ".";
    }
}
