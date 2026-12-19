namespace CleanAnalog.Core.Cli;

/// <summary>What one cleanctl command accepts.</summary>
public sealed record CliCommandSpec(string Name, string Usage, string Summary, IReadOnlyList<string> Flags, IReadOnlyList<string> Options, int MaxPositionals = 0);

/// <summary>A parsed cleanctl command line.</summary>
public sealed record CliArgs
{
    public string? Command { get; init; }
    public IReadOnlySet<string> Flags { get; init; } = new HashSet<string>();
    public IReadOnlyDictionary<string, string> Options { get; init; } = new Dictionary<string, string>();
    public IReadOnlyList<string> Positionals { get; init; } = [];
    public IReadOnlyList<string> Errors { get; init; } = [];

    public bool Has(string flag) => Flags.Contains(flag);
    public string? Option(string name) => Options.TryGetValue(name, out var v) ? v : null;

    public int IntOption(string name, int fallback, int min = int.MinValue, int max = int.MaxValue) =>
        int.TryParse(Option(name), out var v) ? Math.Clamp(v, min, max) : fallback;

    /// <summary>
    /// A whole-number option: <paramref name="fallback"/> when it is not given, an error when it is
    /// not a number or outside <paramref name="min"/>..<paramref name="max"/> (never silently ignored).
    /// </summary>
    public bool TryIntOption(string name, int fallback, int min, int max, out int value, out string? error)
    {
        value = fallback;
        error = null;
        if (Option(name) is not { } raw) return true;
        if (!int.TryParse(raw.Trim(), System.Globalization.NumberStyles.Integer, System.Globalization.CultureInfo.InvariantCulture, out var v))
        {
            error = $"{name} needs a whole number, not \"{raw}\"";
            return false;
        }
        if (v < min || v > max)
        {
            error = $"{name} must be from {min} to {max}";
            return false;
        }
        value = v;
        return true;
    }

    /// <summary>
    /// Parses "command [--flag] [--option value | --option=value] [positional…]". Unknown names,
    /// missing option values and extra positionals become <see cref="Errors"/>; nothing throws.
    /// "-h"/"--help" anywhere asks for help.
    /// </summary>
    public static CliArgs Parse(IReadOnlyList<string> args, IReadOnlyList<CliCommandSpec> commands)
    {
        var errors = new List<string>();
        var flags = new HashSet<string>(StringComparer.Ordinal);
        var options = new Dictionary<string, string>(StringComparer.Ordinal);
        var positionals = new List<string>();
        if (args.Count == 0) return new CliArgs { Command = "help" };

        var name = args[0].ToLowerInvariant();
        if (name is "-h" or "--help" or "/?") return new CliArgs { Command = "help" };
        var spec = commands.FirstOrDefault(c => c.Name == name);
        if (spec == null) return new CliArgs { Command = name, Errors = [$"Unknown command: {args[0]}"] };

        for (int i = 1; i < args.Count; i++)
        {
            var a = args[i];
            if (a is "-h" or "--help") { flags.Add("--help"); continue; }
            if (a.StartsWith("--", StringComparison.Ordinal))
            {
                string key = a, value = "";
                int eq = a.IndexOf('=');
                bool inline = eq > 2;
                if (inline) { key = a[..eq]; value = a[(eq + 1)..]; }
                if (spec.Flags.Contains(key))
                {
                    if (inline) errors.Add($"{key} takes no value");
                    else flags.Add(key);
                }
                else if (spec.Options.Contains(key))
                {
                    if (!inline)
                    {
                        if (i + 1 >= args.Count || args[i + 1].StartsWith("--", StringComparison.Ordinal)) { errors.Add($"{key} needs a value"); continue; }
                        value = args[++i];
                    }
                    options[key] = value;
                }
                else errors.Add($"Unknown option for {spec.Name}: {key}");
            }
            else if (positionals.Count < spec.MaxPositionals) positionals.Add(a);
            else errors.Add($"Unexpected argument: {a}");
        }
        return new CliArgs { Command = spec.Name, Flags = flags, Options = options, Positionals = positionals, Errors = errors };
    }
}

/// <summary>The commands cleanctl knows (spec 29), shared by the tool and its tests.</summary>
public static class CleanctlCommands
{
    public static readonly IReadOnlyList<CliCommandSpec> All =
    [
        new("help", "cleanctl help", "Show this help", [], []),
        new("version", "cleanctl version", "Show the version and the rules version", [], []),
        new("rules", "cleanctl rules [--json]", "List the cleanup rules", ["--json"], []),
        new("scan", "cleanctl scan [--category <id>] [--json] [--demo]", "Find junk (read-only)", ["--json", "--demo"], ["--category"]),
        new("clean", "cleanctl clean [--all | --category <id>] [--execute [--yes]] [--demo]",
            "Remove junk. Dry run unless --execute; Safe items only unless --all", ["--all", "--execute", "--yes", "--demo", "--json"], ["--category"]),
        new("history", "cleanctl history [--limit <n>] [--module <id>] [--json] [--demo]", "Show the operation log", ["--json", "--demo"], ["--limit", "--module"]),
    ];

    /// <summary>Plain-text help, like the Mac tool.</summary>
    public static string Usage()
    {
        var w = All.Max(c => c.Usage.Length);
        var lines = new List<string>
        {
            "cleanctl: CleanAnalog from the command line.",
            "",
            "Usage:",
        };
        lines.AddRange(All.Select(c => "  " + c.Usage.PadRight(w) + "  " + c.Summary));
        lines.Add("");
        lines.Add("clean is a dry run unless --execute is given. Real removals go to the Recycle Bin");
        lines.Add("(rebuildable caches are deleted only if Settings says so), follow Exclusions and the");
        lines.Add("safety rules, and are written to the operation log. --demo uses a made-up PC in %TEMP%.");
        return string.Join(Environment.NewLine, lines);
    }
}
