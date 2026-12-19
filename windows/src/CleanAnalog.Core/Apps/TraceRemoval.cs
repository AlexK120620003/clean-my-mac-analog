using System.Text.Json;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Removal;
using CleanAnalog.Core.Safety;
using CleanAnalog.Core.Services;

namespace CleanAnalog.Core.Apps;

/// <summary>What happened to one trace.</summary>
public sealed record TraceOutcome(AppTrace Trace, bool Done, string? Error);

/// <summary>One thing Undo can put back.</summary>
public sealed record UndoStep
{
    /// <summary>"reg-user", "reg-machine", "service", "task", "firewall".</summary>
    public required string Kind { get; init; }
    public required string Target { get; init; }
    public string? File { get; init; }
    public string? BinaryPath { get; init; }
    public string? StartMode { get; init; }
    public string? DisplayName { get; init; }
    public string? Direction { get; init; }
    public string? Action { get; init; }
    public string? Program { get; init; }
    public string? Protocol { get; init; }
    public string? LocalPorts { get; init; }
}

/// <summary>Saved next to the backups as undo.json; the .reg files there also restore by double-click.</summary>
public sealed record UndoManifest
{
    public string Id { get; init; } = DateTimeOffset.Now.ToString("yyyyMMdd-HHmmss") + "-" + Guid.NewGuid().ToString("N")[..6];
    public DateTimeOffset Date { get; init; } = DateTimeOffset.Now;
    public required string Title { get; init; }
    public string Folder { get; init; } = "";
    public List<UndoStep> Steps { get; init; } = [];
}

public sealed record TraceRemovalReport
{
    public bool DryRun { get; init; }
    public IReadOnlyList<TraceOutcome> Outcomes { get; init; } = [];
    public IReadOnlyList<RemoveReport> FileReports { get; init; } = [];
    public UndoManifest? Undo { get; init; }
    public int Done => Outcomes.Count(o => o.Done);
    public int Failed => Outcomes.Count(o => !o.Done);
    public long Bytes => Outcomes.Where(o => o.Done).Sum(o => o.Trace.SizeBytes);
    public bool CanUndo => !DryRun && ((Undo?.Steps.Count ?? 0) > 0 || FileReports.Any(r => r.CanUndo));
}

/// <summary>What trace removal needs from the system. Fakes in tests and demo mode.</summary>
public sealed class TraceActions
{
    public required IRegistryEditor Registry { get; init; }
    public required IElevatedRunner Elevated { get; init; }
    public required ICommandRunner Commands { get; init; }
    public required PathEnvironment Env { get; init; }
    /// <summary>Removes files through SafeRemover (Recycle Bin, policy, journal).</summary>
    public required Func<IReadOnlyList<ScanItem>, RemoveRequest, Task<RemoveReport>> RemoveFiles { get; init; }
    /// <summary>Moves an install folder under Program Files to the Recycle Bin with administrator rights. Returns an error or null.</summary>
    public required Func<string, CancellationToken, Task<string?>> RecycleProgramFolder { get; init; }
    public required Func<SafetyPolicy> Policy { get; init; }
    /// <summary>Where backups go: one subfolder per removal.</summary>
    public required string BackupRoot { get; init; }
    /// <summary>
    /// Optional read-only check: true when a file (or a file inside a folder) is open in another
    /// program. Such items are not moved half-way; they are reported as in use, so they can be
    /// closed or removed at the next restart.
    /// </summary>
    public Func<string, bool>? InUse { get; init; }
}

/// <summary>
/// Removes reviewed traces in a safe order: services, tasks and firewall rules first (each saved
/// for Undo), then registry keys (exported to .reg first; HKCU directly, HKLM in one elevated
/// <c>reg import</c>), then files through SafeRemover to the Recycle Bin. Dry run only reports.
/// Protected traces are never touched.
/// </summary>
public sealed class TraceRemover(TraceActions a)
{
    public const string ModuleId = "uninstaller";
    /// <summary>The error of an item that is open in another program (the same text SafeRemover uses).</summary>
    public const string InUseMessage = "In use by another program";
    static readonly JsonSerializerOptions Json = new() { WriteIndented = true };

    public static bool IsInUse(TraceOutcome o) => !o.Done && o.Error != null && o.Error.StartsWith(InUseMessage, StringComparison.Ordinal);

    public async Task<TraceRemovalReport> RemoveAsync(IReadOnlyList<AppTrace> traces, bool dryRun, string title, CancellationToken ct = default)
    {
        var outcomes = new List<TraceOutcome>();
        var todo = new List<AppTrace>();
        foreach (var t in traces)
        {
            if (t.IsProtected) outcomes.Add(new(t, false, "Protected: " + t.ProtectedReason));
            else todo.Add(t);
        }
        // Keys below another selected key go with it, and so do values inside a selected key.
        todo = todo.Where(t => t.Key == null || !todo.Any(o => o != t && o.Kind == TraceKind.RegistryKey && o.Key != null
            && (t.Kind == TraceKind.RegistryValue ? o.Key.Contains(t.Key) : !o.Key.Equals(t.Key) && o.Key.Contains(t.Key)))).ToList();

        if (dryRun)
        {
            // Report exactly what the real run does: admin-only files outside Program Files are skipped there.
            var skipped = todo.Where(t => t.SkippedForAdmin(a.Env)).ToList();
            outcomes.AddRange(skipped.Select(t => new TraceOutcome(t, false, "Needs administrator rights, skipped")));
            todo = todo.Except(skipped).ToList();
            outcomes.AddRange(todo.Select(t => new TraceOutcome(t, true, null)));
            var dryFiles = todo.Where(t => t.IsFile && t.Item != null).Select(t => t.Item!).ToList();
            var fr = dryFiles.Count == 0 ? null : await a.RemoveFiles(dryFiles, Request(dryFiles, true, title, null));
            return new TraceRemovalReport { DryRun = true, Outcomes = outcomes, FileReports = fr == null ? [] : [fr] };
        }

        var manifest = new UndoManifest { Title = title };
        var folder = Path.Combine(a.BackupRoot, manifest.Id);
        manifest = manifest with { Folder = folder };
        Directory.CreateDirectory(folder);

        foreach (var t in todo.Where(t => t.Kind == TraceKind.Service)) outcomes.Add(await Service(t, manifest, ct));
        foreach (var t in todo.Where(t => t.Kind == TraceKind.ScheduledTask)) outcomes.Add(await TaskTrace(t, manifest, folder, ct));
        foreach (var t in todo.Where(t => t.Kind == TraceKind.FirewallRule)) outcomes.Add(await Firewall(t, manifest, ct));
        outcomes.AddRange(await Registry(todo.Where(t => t.Kind == TraceKind.RegistryKey && t.Key != null).ToList(), manifest, folder, ct));
        outcomes.AddRange(await Values(todo.Where(t => t.Kind == TraceKind.RegistryValue && t.Key != null && t.ValueName != null).ToList(), manifest, folder, ct));
        var files = todo.Where(t => t.IsFile && t.Item != null).ToList();
        if (a.InUse is { } inUse)
        {
            var busy = files.Where(t => { try { return inUse(t.Target); } catch { return false; } }).ToList();
            outcomes.AddRange(busy.Select(t => new TraceOutcome(t, false, InUseMessage)));
            files = files.Except(busy).ToList();
        }
        var (fileOutcomes, reports) = await Files(files, title, ct);
        outcomes.AddRange(fileOutcomes);

        if (manifest.Steps.Count > 0) File.WriteAllText(Path.Combine(folder, "undo.json"), JsonSerializer.Serialize(manifest, Json));
        else try { Directory.Delete(folder, true); } catch { }
        return new TraceRemovalReport { DryRun = false, Outcomes = outcomes, FileReports = reports, Undo = manifest };
    }

    RemoveRequest Request(IReadOnlyList<ScanItem> items, bool dry, string title, string? programFolder) => new()
    {
        ModuleId = ModuleId,
        Scope = TraceFiles.ScopeFor(items, a.Env, programFolder),
        DryRun = dry,
        Title = title,
    };

    static string? Err(CommandResult r, string what) =>
        r.ExitCode == 1223 ? "The administrator prompt was cancelled" : r.Ok ? null : $"{what} failed" + (r.StdErr.Length > 0 ? ": " + r.StdErr.Trim() : $" (exit code {r.ExitCode})");

    async Task<TraceOutcome> Service(AppTrace t, UndoManifest m, CancellationToken ct)
    {
        var s = t.Service!;
        try
        {
            var r = await a.Elevated.RunAsync(PrivilegedCommand.ServiceRemove(s.Name), ct);
            if (Err(r, "Removing the service") is { } e) return new(t, false, e);
            if (s.PathName != null)
                m.Steps.Add(new UndoStep { Kind = "service", Target = s.Name, BinaryPath = s.PathName, StartMode = s.StartMode, DisplayName = s.DisplayName });
            return new(t, true, null);
        }
        catch (ArgumentException ex) { return new(t, false, ex.Message); }
    }

    async Task<TraceOutcome> TaskTrace(AppTrace t, UndoManifest m, string folder, CancellationToken ct)
    {
        try
        {
            // Back up the task's XML first (reading needs no administrator rights).
            var schtasks = Path.Combine(a.Env.Windows, "System32", "schtasks.exe");
            var q = await a.Commands.RunAsync(schtasks, ["/query", "/tn", t.Target, "/xml"], TimeSpan.FromSeconds(30), ct);
            if (!q.Ok || !q.StdOut.Contains("<Task", StringComparison.Ordinal)) return new(t, false, "Could not back up the task, so it was kept");
            var xml = Path.Combine(folder, "task-" + m.Steps.Count + ".xml");
            File.WriteAllText(xml, q.StdOut.TrimStart(), System.Text.Encoding.Unicode);
            var r = await a.Elevated.RunAsync(PrivilegedCommand.TaskDelete(t.Target), ct);
            if (Err(r, "Removing the task") is { } e) return new(t, false, e);
            m.Steps.Add(new UndoStep { Kind = "task", Target = t.Target, File = xml });
            return new(t, true, null);
        }
        catch (ArgumentException ex) { return new(t, false, ex.Message); }
    }

    async Task<TraceOutcome> Firewall(AppTrace t, UndoManifest m, CancellationToken ct)
    {
        var rule = t.Rule!;
        try
        {
            var r = await a.Elevated.RunAsync(PrivilegedCommand.FirewallRuleRemove(rule.Id), ct);
            if (Err(r, "Removing the rule") is { } e) return new(t, false, e);
            if (rule.Program != null)
                m.Steps.Add(new UndoStep
                {
                    Kind = "firewall", Target = rule.Id, DisplayName = rule.Name, Direction = rule.Direction, Action = rule.Action,
                    Program = rule.Program, Protocol = rule.Protocol, LocalPorts = rule.LocalPorts,
                });
            return new(t, true, null);
        }
        catch (ArgumentException ex) { return new(t, false, ex.Message); }
    }

    async Task<IReadOnlyList<TraceOutcome>> Registry(IReadOnlyList<AppTrace> keys, UndoManifest m, string folder, CancellationToken ct)
    {
        var outcomes = new List<TraceOutcome>();
        // The hard list is checked again right before removal.
        var ok = new List<AppTrace>();
        foreach (var t in keys)
        {
            if (RegistryProtection.Check(t.Key!) is { } why) outcomes.Add(new(t, false, "Protected: " + why));
            else if (a.Registry.RawValues(t.Key!.Hive, t.Key.Path, t.Key.View) == null) outcomes.Add(new(t, false, "No longer exists"));
            else ok.Add(t);
        }
        foreach (var hive in new[] { RegHive.CurrentUser, RegHive.LocalMachine })
        {
            ct.ThrowIfCancellationRequested();
            var group = ok.Where(t => t.Key!.Hive == hive).ToList();
            if (group.Count == 0) continue;
            var tag = hive == RegHive.CurrentUser ? "user" : "machine";
            var backup = Path.Combine(folder, $"registry-{tag}.reg");
            try
            {
                var text = RegFile.Export(a.Registry, group.Select(t => t.Key!));
                if (text == null) { outcomes.AddRange(group.Select(t => new TraceOutcome(t, false, "No longer exists"))); continue; }
                RegFile.Save(backup, text);
            }
            catch (Exception ex)
            {
                outcomes.AddRange(group.Select(t => new TraceOutcome(t, false, "Could not back it up, so it was kept: " + ex.Message)));
                continue;
            }
            if (hive == RegHive.CurrentUser)
            {
                var done = 0;
                foreach (var t in group)
                {
                    try { a.Registry.DeleteKeyTree(t.Key!.Hive, t.Key.Path, t.Key.View); outcomes.Add(new(t, true, null)); done++; }
                    catch (Exception ex) { outcomes.Add(new(t, false, ex.Message)); }
                }
                if (done > 0) m.Steps.Add(new UndoStep { Kind = "reg-user", Target = "HKCU", File = backup });
            }
            else
            {
                var script = Path.Combine(folder, "remove-machine.reg");
                RegFile.Save(script, RegFile.DeleteScript(group.Select(t => t.Key!)));
                CommandResult r;
                try { r = await a.Elevated.RunAsync(PrivilegedCommand.RegImport(script), ct); }
                catch (ArgumentException ex) { r = new CommandResult(-1, "", ex.Message); }
                var err = Err(r, "Removing the keys");
                // Check each key: reg import reports one exit code for the whole file.
                foreach (var t in group)
                {
                    var gone = a.Registry.RawValues(t.Key!.Hive, t.Key.Path, t.Key.View) == null;
                    outcomes.Add(new(t, gone, gone ? null : err ?? "Still there"));
                }
                if (group.Any(t => a.Registry.RawValues(t.Key!.Hive, t.Key.Path, t.Key.View) == null))
                    m.Steps.Add(new UndoStep { Kind = "reg-machine", Target = "HKLM", File = backup });
            }
        }
        return outcomes;
    }

    bool HasValue(AppTrace t) =>
        a.Registry.RawValues(t.Key!.Hive, t.Key.Path, t.Key.View)?.Any(v => v.Name.Equals(t.ValueName, StringComparison.OrdinalIgnoreCase)) == true;

    /// <summary>
    /// Single values in keys that stay (Install Tracker v2): only those values are exported to a
    /// .reg backup, then deleted (HKCU in-process, HKLM with one elevated <c>reg import</c> of
    /// <c>"name"=-</c> lines). Undo re-imports the backup.
    /// </summary>
    async Task<IReadOnlyList<TraceOutcome>> Values(IReadOnlyList<AppTrace> values, UndoManifest m, string folder, CancellationToken ct)
    {
        var outcomes = new List<TraceOutcome>();
        var ok = new List<AppTrace>();
        foreach (var t in values)
        {
            if (RegistryValueProtection.Check(t.Key!, t.ValueName!) is { } why) outcomes.Add(new(t, false, "Protected: " + why));
            else if (!HasValue(t)) outcomes.Add(new(t, false, "No longer exists"));
            else ok.Add(t);
        }
        foreach (var hive in new[] { RegHive.CurrentUser, RegHive.LocalMachine })
        {
            ct.ThrowIfCancellationRequested();
            var group = ok.Where(t => t.Key!.Hive == hive).ToList();
            if (group.Count == 0) continue;
            var tag = hive == RegHive.CurrentUser ? "user" : "machine";
            var backup = Path.Combine(folder, $"values-{tag}.reg");
            var refs = group.Select(t => (t.Key!, t.ValueName!)).ToList();
            try
            {
                var text = RegFile.ExportValues(a.Registry, refs);
                if (text == null) { outcomes.AddRange(group.Select(t => new TraceOutcome(t, false, "No longer exists"))); continue; }
                RegFile.Save(backup, text);
            }
            catch (Exception ex)
            {
                outcomes.AddRange(group.Select(t => new TraceOutcome(t, false, "Could not back it up, so it was kept: " + ex.Message)));
                continue;
            }
            if (hive == RegHive.CurrentUser)
            {
                var done = 0;
                foreach (var t in group)
                {
                    try
                    {
                        a.Registry.DeleteValue(t.Key!.Hive, t.Key.Path, t.ValueName!, t.Key.View);
                        var gone = !HasValue(t);
                        outcomes.Add(new(t, gone, gone ? null : "Still there"));
                        if (gone) done++;
                    }
                    catch (Exception ex) { outcomes.Add(new(t, false, ex.Message)); }
                }
                if (done > 0) m.Steps.Add(new UndoStep { Kind = "reg-user", Target = "HKCU values", File = backup });
            }
            else
            {
                var script = Path.Combine(folder, "remove-values-machine.reg");
                RegFile.Save(script, RegFile.DeleteValuesScript(refs));
                CommandResult r;
                try { r = await a.Elevated.RunAsync(PrivilegedCommand.RegImport(script), ct); }
                catch (ArgumentException ex) { r = new CommandResult(-1, "", ex.Message); }
                var err = Err(r, "Removing the values");
                var any = false;
                foreach (var t in group)
                {
                    var gone = !HasValue(t);
                    any |= gone;
                    outcomes.Add(new(t, gone, gone ? null : err ?? "Still there"));
                }
                if (any) m.Steps.Add(new UndoStep { Kind = "reg-machine", Target = "HKLM values", File = backup });
            }
        }
        return outcomes;
    }

    async Task<(IReadOnlyList<TraceOutcome>, IReadOnlyList<RemoveReport>)> Files(IReadOnlyList<AppTrace> files, string title, CancellationToken ct)
    {
        var outcomes = new List<TraceOutcome>();
        var reports = new List<RemoveReport>();
        // Install folders under Program Files: one elevated move each, after the same policy check.
        foreach (var t in files.Where(t => t.RequiresAdmin && t.Kind == TraceKind.Folder && IsProgramFilesFolder(t.Target)))
        {
            ct.ThrowIfCancellationRequested();
            var scope = new RemovalScope { AllowedProgramFolders = [t.Target] };
            var d = a.Policy().Check(t.Target, scope);
            if (!d.Allowed || !AppFolder.IsSpecific(t.Target, a.Env)) { outcomes.Add(new(t, false, d.Reason ?? "A shared folder")); continue; }
            if (!Directory.Exists(t.Target)) { outcomes.Add(new(t, false, "No longer exists")); continue; }
            var err = await a.RecycleProgramFolder(t.Target, ct);
            outcomes.Add(new(t, err == null && !Directory.Exists(t.Target), err ?? (Directory.Exists(t.Target) ? "Still there" : null)));
        }
        var rest = files.Where(t => !(t.RequiresAdmin && t.Kind == TraceKind.Folder && IsProgramFilesFolder(t.Target))).ToList();
        foreach (var part in new[] { rest.Where(t => TraceFiles.IsDesktopShortcut(t.Item!, a.Env)).ToList(), rest.Where(t => !TraceFiles.IsDesktopShortcut(t.Item!, a.Env)).ToList() })
        {
            if (part.Count == 0) continue;
            var items = part.Select(t => t.Item!).ToList();
            var report = await a.RemoveFiles(items, Request(items, false, title, null));
            reports.Add(report);
            foreach (var t in part)
            {
                if (report.Removed.Any(i => i.Id == t.Item!.Id)) outcomes.Add(new(t, true, null));
                else if (report.SkippedAdmin.Any(i => i.Id == t.Item!.Id)) outcomes.Add(new(t, false, "Needs administrator rights, skipped"));
                else outcomes.Add(new(t, false, report.Failed.FirstOrDefault(f => f.Item.Id == t.Item!.Id)?.Message ?? "Not removed"));
            }
        }
        return (outcomes, reports);
    }

    bool IsProgramFilesFolder(string p) => PathUtil.IsStrictlyInside(p, a.Env.ProgramFiles) || PathUtil.IsStrictlyInside(p, a.Env.ProgramFilesX86);

    /// <summary>Puts back what a removal took (registry from the .reg backups, services, tasks, rules). Files are restored by SafeRemover.Undo.</summary>
    public async Task<(int Restored, IReadOnlyList<string> Errors)> UndoAsync(UndoManifest m, CancellationToken ct = default)
    {
        int ok = 0;
        var errors = new List<string>();
        // Reverse order: registry before the services and tasks that may need it.
        foreach (var s in Enumerable.Reverse(m.Steps))
        {
            ct.ThrowIfCancellationRequested();
            try
            {
                string? err = null;
                switch (s.Kind)
                {
                    case "reg-user":
                        RegFile.Apply(a.Registry, RegFile.Parse(File.ReadAllText(s.File!)), k => k.Hive == RegHive.CurrentUser);
                        break;
                    case "reg-machine":
                        err = Err(await a.Elevated.RunAsync(PrivilegedCommand.RegImport(s.File!), ct), "Restoring the keys");
                        break;
                    case "service":
                        err = Err(await a.Elevated.RunAsync(PrivilegedCommand.ServiceCreate(s.Target, s.BinaryPath!, s.StartMode ?? "Manual", s.DisplayName ?? s.Target), ct), "Recreating the service");
                        break;
                    case "task":
                        err = Err(await a.Elevated.RunAsync(PrivilegedCommand.TaskCreateFromXml(s.Target, s.File!), ct), "Recreating the task");
                        break;
                    case "firewall":
                        err = Err(await a.Elevated.RunAsync(PrivilegedCommand.FirewallRuleAdd(s.DisplayName ?? s.Target, s.Direction ?? "In", s.Action ?? "Allow", s.Program!, s.Protocol, s.LocalPorts), ct), "Re-adding the rule");
                        break;
                }
                if (err == null) ok++; else errors.Add(s.Target + ": " + err);
            }
            catch (Exception ex) { errors.Add(s.Target + ": " + ex.Message); }
        }
        return (ok, errors);
    }

    public static UndoManifest? LoadManifest(string folder)
    {
        var p = Path.Combine(folder, "undo.json");
        try { return File.Exists(p) ? JsonSerializer.Deserialize<UndoManifest>(File.ReadAllText(p), Json) : null; } catch { return null; }
    }
}
