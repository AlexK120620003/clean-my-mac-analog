using System.Text.Json;
using System.Text.Json.Serialization;
using CleanAnalog.Core.Cli;
using CleanAnalog.Core.FileSystem;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.History;
using CleanAnalog.Core.Journal;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Removal;
using CleanAnalog.Core.Rules;
using CleanAnalog.Core.Safety;
using CleanAnalog.Core.Services;
using CleanAnalog.Core.Settings;
using CleanAnalog.Platform.FileSystem;
using CleanAnalog.Platform.Services;

namespace CleanAnalog.Cli;

/// <summary>
/// cleanctl (spec 29): the System Junk rules from a console. scan and history only read.
/// clean is a dry run unless --execute; real runs go through SafeRemover (Recycle Bin, policy,
/// exclusions, journal) exactly like the app. --demo works on a made-up PC under %TEMP%.
/// </summary>
static class Program
{
    static readonly JsonSerializerOptions Json = new()
    {
        WriteIndented = true,
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        Converters = { new JsonStringEnumConverter(JsonNamingPolicy.CamelCase) },
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
        // Console output, never HTML: Cyrillic and other non-Latin paths stay readable instead of \uXXXX.
        Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
    };

    static int Main(string[] argv)
    {
        Console.OutputEncoding = System.Text.Encoding.UTF8;
        var args = CliArgs.Parse(argv, CleanctlCommands.All);
        if (args.Errors.Count > 0)
        {
            foreach (var e in args.Errors) Console.Error.WriteLine("cleanctl: " + e);
            Console.Error.WriteLine("Run \"cleanctl help\" for the commands.");
            return 2;
        }
        if (args.Has("--help") || args.Command == "help") { Console.WriteLine(CleanctlCommands.Usage()); return 0; }

        using var cts = new CancellationTokenSource();
        Console.CancelKeyPress += (_, e) => { e.Cancel = true; cts.Cancel(); };
        try
        {
            return args.Command switch
            {
                "version" => Version(),
                "rules" => Rules(args),
                "scan" => Scan(args, cts.Token),
                "clean" => Clean(args, cts.Token).GetAwaiter().GetResult(),
                "history" => History(args),
                _ => 2,
            };
        }
        catch (OperationCanceledException) { Console.Error.WriteLine("Cancelled."); return 130; }
        catch (Exception ex) { Console.Error.WriteLine("cleanctl: " + ex.Message); return 1; }
    }

    // ----- environment -----

    sealed record Machine(PathEnvironment Env, IRecycleBin Bin, IRecycleBinEmptier? Emptier, OperationJournal Journal, AppSettings Settings, bool Demo);

    static Machine Open(CliArgs args)
    {
        if (args.Has("--demo"))
        {
            var root = Path.Combine(Path.GetTempPath(), "cleanctl-demo");
            var env = PathEnvironment.Demo(Path.Combine(root, "machine"));
            DemoMachine.EnsureSeeded(env);
            return new Machine(env, new FolderRecycleBin(Path.Combine(root, "RecycleBin")), null,
                new OperationJournal(Path.Combine(root, "operations.jsonl")), new AppSettings(), true);
        }
        var real = PlatformPaths.Real();
        // Settings are read, never written: Exclusions and the permanent-delete preference apply here too.
        var settings = new SettingsStore(SettingsStore.DefaultPath(real.RoamingAppData)).Load();
        var bin = new WindowsRecycleBin();
        return new Machine(real, bin, bin, new OperationJournal(OperationJournal.DefaultPath(real.LocalAppData)), settings, false);
    }

    static ScanResult RunScan(Machine m, CliArgs args, CancellationToken ct, out List<CleanupRule> rules)
    {
        var ruleSet = RuleSet.LoadBuiltIn();
        rules = ruleSet.Rules.Where(r => r.Module == "junk").ToList();
        if (m.Demo) rules = rules.Where(r => r.Special != "recycle-bin").ToList();
        if (args.Option("--category") is { } cat)
        {
            rules = rules.Where(r => r.Id.Equals(cat, StringComparison.OrdinalIgnoreCase)
                                     || r.GroupName.Equals(cat, StringComparison.OrdinalIgnoreCase)).ToList();
            if (rules.Count == 0) throw new ArgumentException($"No rule or group named \"{cat}\". See \"cleanctl rules\".");
        }
        var sizer = new DirectorySizer(new WindowsAllocatedSize());
        var handlers = new List<ISpecialRuleHandler> { new IosBackupHandler(sizer) };
        if (m.Emptier != null) handlers.Add(new RecycleBinRuleHandler(m.Emptier));
        var scanner = new RuleScanner(m.Env, new SafetyPolicy(m.Env, m.Settings.Exclusions), new WindowsProcessNames(), sizer, handlers);
        var interactive = !Console.IsErrorRedirected && !args.Has("--json");
        var progress = interactive ? new Progress<ScanProgress>(p =>
        {
            var line = $"Scanning… {p.ItemsFound:N0} items, {Fmt.Bytes(p.BytesFound)}";
            Console.Error.Write("\r" + line.PadRight(60));
        }) : null;
        var result = scanner.Scan(rules, progress, ct);
        if (interactive) Console.Error.Write("\r" + new string(' ', 60) + "\r");
        return result;
    }

    // ----- commands -----

    static int Version()
    {
        var rules = RuleSet.LoadBuiltIn();
        var v = typeof(Program).Assembly.GetName().Version?.ToString(3) ?? "0.1.0";
        Console.WriteLine($"cleanctl {v} · rules v{rules.Version} · {rules.Rules.Count} cleanup rules");
        return 0;
    }

    static int Rules(CliArgs args)
    {
        var rules = RuleSet.LoadBuiltIn().Rules.Where(r => r.Module == "junk").ToList();
        if (args.Has("--json"))
        {
            Console.WriteLine(JsonSerializer.Serialize(rules.Select(r => new { r.Id, r.Title, group = r.GroupName, risk = r.Risk.Label(), mode = r.Mode.ToString().ToLowerInvariant(), r.RequiresAdmin, r.Paths }), Json));
            return 0;
        }
        var w = rules.Max(r => r.Id.Length);
        foreach (var g in rules.GroupBy(r => r.GroupName))
        {
            Console.WriteLine(g.Key);
            foreach (var r in g)
                Console.WriteLine($"  {r.Id.PadRight(w)}  {r.Risk.Label(),-8} {(r.Mode == RemovalMode.Delete ? "delete" : "trash"),-7}{(r.RequiresAdmin ? "admin  " : "       ")}{r.Title}");
        }
        Console.WriteLine();
        Console.WriteLine($"{rules.Count} rules. Use an id or a group name with --category.");
        return 0;
    }

    static int Scan(CliArgs args, CancellationToken ct)
    {
        var m = Open(args);
        var result = RunScan(m, args, ct, out _);
        if (args.Has("--json"))
        {
            Console.WriteLine(JsonSerializer.Serialize(new
            {
                demo = m.Demo,
                totalBytes = result.TotalBytes,
                items = result.Items.Select(i => new { i.Path, name = i.DisplayName, category = i.CategoryId, i.SizeBytes, risk = i.Risk.Label(), i.RequiresAdmin, mode = i.Mode.ToString().ToLowerInvariant(), selected = i.SelectedByDefault }),
                inaccessible = result.Inaccessible,
            }, Json));
            return 0;
        }
        PrintItems(m, result.Items);
        if (result.Inaccessible.Count > 0) Console.WriteLine($"{Fmt.Count(result.Inaccessible.Count, "folder")} could not be read (access denied).");
        Console.WriteLine($"Found {Fmt.Bytes(result.TotalBytes)} in {Fmt.Count(result.Items.Count, "item")}{(m.Demo ? " on the demo PC" : "")}. Nothing was removed.");
        return 0;
    }

    static void PrintItems(Machine m, IReadOnlyList<ScanItem> items)
    {
        foreach (var g in items.GroupBy(i => i.CategoryId).OrderByDescending(g => g.Sum(i => i.SizeBytes)))
        {
            Console.WriteLine($"{g.Key}  {Fmt.Bytes(g.Sum(i => i.SizeBytes))}");
            foreach (var i in g.OrderByDescending(i => i.SizeBytes).Take(15))
                Console.WriteLine($"  {Fmt.Bytes(i.SizeBytes),10}  {i.Risk.Label(),-7} {(i.RequiresAdmin ? "admin " : "")}{m.Env.Pretty(i.Path)}");
            if (g.Count() > 15) Console.WriteLine($"  … and {g.Count() - 15:N0} more");
        }
    }

    static async Task<int> Clean(CliArgs args, CancellationToken ct)
    {
        // A real run that cannot ask (no console, or --json output) needs --yes: say so before scanning and listing anything.
        if (args.Has("--execute") && !args.Has("--yes") && (Console.IsInputRedirected || args.Has("--json")))
        {
            Console.Error.WriteLine("cleanctl: --execute needs --yes when input is not a console or with --json. Nothing changed.");
            return 2;
        }
        var m = Open(args);
        var result = RunScan(m, args, ct, out _);
        var picked = result.Items
            .Where(i => i.Tag != "recycle-bin")              // emptying the bin is the app's job
            .Where(i => args.Has("--all") || (i.Risk == Risk.Safe && i.SelectedByDefault))   // Safe only unless --all
            .ToList();
        var admin = picked.Count(i => i.RequiresAdmin);
        picked = picked.Where(i => !i.RequiresAdmin).ToList();
        bool execute = args.Has("--execute");

        if (!args.Has("--json"))
        {
            PrintItems(m, picked);
            if (admin > 0) Console.WriteLine($"{Fmt.Count(admin, "item")} need administrator rights and are skipped. Use the app for those.");
        }
        if (picked.Count == 0) { Console.WriteLine("Nothing to clean."); return 0; }

        if (execute && !args.Has("--yes"))
        {
            Console.Write($"Move {Fmt.Count(picked.Count, "item")} ({Fmt.Bytes(picked.Sum(i => i.SizeBytes))}) to the Recycle Bin{(m.Settings.DeleteRebuildablePermanently ? " (rebuildable caches deleted)" : "")}? [y/N] ");
            var answer = Console.ReadLine()?.Trim().ToLowerInvariant();
            if (answer is not ("y" or "yes")) { Console.WriteLine("Nothing changed."); return 0; }
        }

        var remover = new SafeRemover(m.Bin, new FileDeleter(), new WindowsVolumeInfo(), m.Journal, () => new SafetyPolicy(m.Env, m.Settings.Exclusions));
        var report = await remover.RemoveAsync(picked, new RemoveRequest
        {
            ModuleId = "junk",
            Scope = picked.ScopeFromItems(),
            DryRun = !execute,
            DeleteRebuildablePermanently = m.Settings.DeleteRebuildablePermanently,
            Title = "cleanctl clean",
        }, ct);

        if (args.Has("--json"))
        {
            Console.WriteLine(JsonSerializer.Serialize(new
            {
                dryRun = report.DryRun, removed = report.Removed.Count, failed = report.Failed.Select(f => new { f.Item.Path, f.Message }),
                skippedAdmin = report.SkippedAdmin.Count + admin, estimatedBytes = report.EstimatedBytes, measuredBytes = report.MeasuredBytes,
            }, Json));
            return report.Failed.Count == 0 ? 0 : 1;
        }
        foreach (var f in report.Failed) Console.WriteLine($"  failed: {m.Env.Pretty(f.Item.Path)}: {f.Message}");
        if (report.DryRun)
            Console.WriteLine($"Dry run: would remove {Fmt.Count(report.Removed.Count, "item")}, about {Fmt.Bytes(report.EstimatedBytes)}. Nothing changed. Add --execute to clean.");
        else
            Console.WriteLine($"Removed {Fmt.Count(report.Removed.Count, "item")}, {Fmt.Bytes(report.MeasuredBytes ?? report.EstimatedBytes)} freed"
                              + (report.Trashed.Count > 0 ? ". They are in the Recycle Bin; History in the app can put them back." : "."));
        return report.Failed.Count == 0 ? 0 : 1;
    }

    static int History(CliArgs args)
    {
        if (!args.TryIntOption("--limit", 20, 1, 10_000, out var limit, out var limitError))
        {
            Console.Error.WriteLine("cleanctl: " + limitError);
            return 2;
        }
        var m = Open(args);
        var records = OperationHistory.Filter(m.Journal.ReadAll(), new HistoryFilter { Module = args.Option("--module") }).Take(limit).ToList();
        if (args.Has("--json")) { Console.WriteLine(HistoryExport.Render(records, HistoryExportFormat.Json)); return 0; }
        if (records.Count == 0) { Console.WriteLine("No operations yet."); return 0; }
        foreach (var r in records)
        {
            var freed = OperationHistory.CountsAsDiskSpace(r) ? Fmt.Bytes(OperationHistory.FreedBytes(r)) : "—";
            var title = r.Title ?? Fmt.Count(r.Succeeded, "item");
            Console.WriteLine($"{r.Date.ToLocalTime():yyyy-MM-dd HH:mm}  {r.Module,-12} {OperationHistory.Destination(r),-12} {freed,10}  {OperationHistory.Status(r).Text,-10} {title}");
        }
        Console.WriteLine($"{Fmt.Count(records.Count, "operation")} shown. Log: {m.Journal.FilePath}");
        return 0;
    }
}

/// <summary>A tiny made-up PC for --demo, rebuilt when cleaned out.</summary>
static class DemoMachine
{
    public static void EnsureSeeded(PathEnvironment env)
    {
        var old = DateTime.Now.AddDays(-30);
        void File(string path, int kb)
        {
            if (System.IO.File.Exists(path)) return;
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            System.IO.File.WriteAllBytes(path, new byte[kb * 1024]);
            System.IO.File.SetLastWriteTime(path, old);
            System.IO.File.SetLastAccessTime(path, old);
        }
        File(Path.Combine(env.LocalAppData, "Google", "Chrome", "User Data", "Default", "Cache", "Cache_Data", "data_1"), 900);
        File(Path.Combine(env.LocalAppData, "Google", "Chrome", "User Data", "Default", "Code Cache", "js", "index"), 300);
        File(Path.Combine(env.LocalAppData, "Microsoft", "Edge", "User Data", "Default", "Cache", "Cache_Data", "data_0"), 600);
        File(Path.Combine(env.RoamingAppData, "Slack", "Cache", "Cache_Data", "f_000001"), 450);
        File(Path.Combine(env.RoamingAppData, "Code", "GPUCache", "data_1"), 120);
        File(Path.Combine(env.Temp, "setup-log-1.tmp"), 64);
        File(Path.Combine(env.Temp, "installer_cache", "package.cab"), 2048);
        File(Path.Combine(env.LocalAppData, "Microsoft", "Windows", "INetCache", "IE", "a1b2", "page.htm"), 80);
        foreach (var d in new[] { env.Documents, env.Desktop, env.Downloads }) Directory.CreateDirectory(d);
        File(Path.Combine(env.Documents, "Notes.txt"), 2);
    }
}
