using System.Xml.Linq;
using CleanAnalog.Core.Apps;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Services;

namespace CleanAnalog.Core.Startup;

/// <summary>A scheduled task as `schtasks /query /xml` describes it.</summary>
public sealed record TaskInfo(string Path, bool Enabled, bool AtLogon, bool AtBoot, string? Command, string? Arguments,
    string? Author, string? Description, bool Hidden, string? UserId);

/// <summary>An auto-start service (WMI Win32_Service).</summary>
public sealed record ServiceInfo(string Name, string DisplayName, string StartMode, bool DelayedStart, string? State, string? PathName, string? Description);

public interface IServiceSource
{
    /// <summary>Services whose start mode is Automatic. Throws when WMI cannot be read.</summary>
    IReadOnlyList<ServiceInfo> AutoStart();
}

/// <summary>Parses the concatenated task XML that `schtasks /query /xml` prints.</summary>
public static class ScheduledTaskXml
{
    public static IReadOnlyList<TaskInfo> Parse(string output)
    {
        var list = new List<TaskInfo>();
        int pos = 0;
        while (true)
        {
            var c = output.IndexOf("<!--", pos, StringComparison.Ordinal);
            if (c < 0) break;
            var ce = output.IndexOf("-->", c, StringComparison.Ordinal);
            if (ce < 0) break;
            var path = output[(c + 4)..ce].Trim();
            var start = output.IndexOf("<Task", ce, StringComparison.Ordinal);
            var next = output.IndexOf("<!--", ce, StringComparison.Ordinal);
            var end = start < 0 ? -1 : output.IndexOf("</Task>", start, StringComparison.Ordinal);
            pos = ce + 3;
            if (start < 0 || end < 0 || (next >= 0 && start > next)) continue;
            // "<Tasks>" also starts with "<Task"; the element we want is followed by a space or '>'.
            if (output.Length > start + 5 && output[start + 5] == 's') continue;
            var xml = output[start..(end + 7)];
            pos = end + 7;
            try { list.Add(ParseOne(path, XElement.Parse(xml))); }
            catch { /* one broken task must not hide the rest */ }
        }
        return list;
    }

    static TaskInfo ParseOne(string path, XElement task)
    {
        XElement? El(XElement? e, string name) => e?.Elements().FirstOrDefault(x => x.Name.LocalName == name);
        string? Val(XElement? e, string name) => El(e, name)?.Value.Trim();
        var settings = El(task, "Settings");
        var triggers = El(task, "Triggers")?.Elements().ToList() ?? [];
        bool TriggerOn(XElement t) => !string.Equals(Val(t, "Enabled"), "false", StringComparison.OrdinalIgnoreCase);
        var exec = El(El(task, "Actions"), "Exec");
        var reg = El(task, "RegistrationInfo");
        var principal = El(El(task, "Principals"), "Principal");
        return new TaskInfo(
            path,
            !string.Equals(Val(settings, "Enabled"), "false", StringComparison.OrdinalIgnoreCase),
            triggers.Any(t => t.Name.LocalName == "LogonTrigger" && TriggerOn(t)),
            triggers.Any(t => t.Name.LocalName == "BootTrigger" && TriggerOn(t)),
            Val(exec, "Command")?.Trim('"'),
            Val(exec, "Arguments"),
            Val(reg, "Author"),
            Val(reg, "Description"),
            string.Equals(Val(settings, "Hidden"), "true", StringComparison.OrdinalIgnoreCase),
            Val(principal, "UserId"));
    }
}

public sealed record StartupScanResult(IReadOnlyList<StartupItem> Items, int HiddenWindowsTasks, int HiddenWindowsServices, IReadOnlyList<string> Problems);

/// <summary>
/// Everything that starts by itself (spec 17, Windows notes): Run and RunOnce keys of HKCU and
/// both HKLM views, the two Startup folders, scheduled tasks that run at sign-in or startup, and
/// automatic services. Windows' own tasks and services are counted, not listed.
/// </summary>
public sealed class StartupScanner(PathEnvironment env, IRegistryReader registry, IShortcutResolver shortcuts,
    ISignatureChecker signatures, ICommandRunner commands, IServiceSource? services)
{
    public const string RunPath = @"Software\Microsoft\Windows\CurrentVersion\Run";
    public const string RunOncePath = @"Software\Microsoft\Windows\CurrentVersion\RunOnce";

    public static string UserStartupFolder(PathEnvironment env) => Path.Combine(FolderIndex.StartMenu(env), "Startup");
    public static string CommonStartupFolder(PathEnvironment env) => Path.Combine(FolderIndex.CommonStartMenu(env), "Startup");

    readonly Dictionary<string, SignatureInfo> _sigCache = new(StringComparer.OrdinalIgnoreCase);

    public async Task<StartupScanResult> ScanAsync(IProgress<string>? progress = null, CancellationToken ct = default)
    {
        var items = new List<StartupItem>();
        var problems = new List<string>();
        progress?.Report(L.T("Reading Run keys…"));
        foreach (var (hive, view, label, slotKey) in new[]
        {
            (RegHive.CurrentUser, RegView.Default, @"HKCU\" + RunPath, StartupApproved.Run),
            (RegHive.LocalMachine, RegView.Registry64, @"HKLM\" + RunPath, StartupApproved.Run),
            (RegHive.LocalMachine, RegView.Registry32, @"HKLM\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run", StartupApproved.Run32),
        })
        {
            ct.ThrowIfCancellationRequested();
            var approved = registry.Values(hive, slotKey, hive == RegHive.LocalMachine ? RegView.Registry64 : RegView.Default);
            foreach (var (name, value) in registry.Values(hive, RunPath, view) ?? new Dictionary<string, object?>())
            {
                if (name.Length == 0 || value is not string cmd || string.IsNullOrWhiteSpace(cmd)) continue;
                var raw = approved?.Bin(name);
                items.Add(FromCommand(new StartupItem
                {
                    Id = StartupItem.MakeId(StartupKind.RunKey, label, name),
                    Name = name,
                    Kind = StartupKind.RunKey,
                    AllUsers = hive == RegHive.LocalMachine,
                    Location = label,
                    Command = cmd,
                    Enabled = StartupApproved.IsEnabled(raw),
                    DisabledAt = StartupApproved.DisabledAt(raw),
                    ApprovedValue = raw,
                    Slot = new ApprovedSlot(hive, slotKey, name),
                }));
            }
        }
        foreach (var (hive, view, label) in new[]
        {
            (RegHive.CurrentUser, RegView.Default, @"HKCU\" + RunOncePath),
            (RegHive.LocalMachine, RegView.Registry64, @"HKLM\" + RunOncePath),
            (RegHive.LocalMachine, RegView.Registry32, @"HKLM\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\RunOnce"),
        })
        {
            foreach (var (name, value) in registry.Values(hive, RunOncePath, view) ?? new Dictionary<string, object?>())
            {
                if (name.Length == 0 || value is not string cmd || string.IsNullOrWhiteSpace(cmd)) continue;
                items.Add(FromCommand(new StartupItem
                {
                    Id = StartupItem.MakeId(StartupKind.RunOnce, label, name),
                    Name = name.TrimStart('!', '*'),
                    Kind = StartupKind.RunOnce,
                    AllUsers = hive == RegHive.LocalMachine,
                    Location = label,
                    Command = cmd,
                }));
            }
        }

        progress?.Report(L.T("Reading Startup folders…"));
        foreach (var (folder, hive, all) in new[] { (UserStartupFolder(env), RegHive.CurrentUser, false), (CommonStartupFolder(env), RegHive.LocalMachine, true) })
        {
            if (!Directory.Exists(folder)) continue;
            var approved = registry.Values(hive, StartupApproved.StartupFolder, hive == RegHive.LocalMachine ? RegView.Registry64 : RegView.Default);
            IEnumerable<string> files;
            try { files = Directory.EnumerateFiles(folder).ToList(); }
            catch (Exception) { problems.Add(L.F("{0} could not be read.", env.Pretty(folder))); continue; }
            foreach (var file in files)
            {
                var fileName = Path.GetFileName(file);
                if (fileName.Equals("desktop.ini", StringComparison.OrdinalIgnoreCase)) continue;
                string? cmd = file;
                string? exe = null, args = null;
                if (file.EndsWith(".lnk", StringComparison.OrdinalIgnoreCase))
                {
                    var info = shortcuts.Resolve(file);
                    exe = info?.Target is { Length: > 0 } t ? Environment.ExpandEnvironmentVariables(t) : null;
                    args = info?.Arguments;
                    cmd = exe == null ? null : new CommandParts(exe, args ?? "").Display;
                }
                var raw = approved?.Bin(fileName);
                var item = new StartupItem
                {
                    Id = StartupItem.MakeId(StartupKind.StartupFolder, folder, fileName),
                    Name = Path.GetFileNameWithoutExtension(fileName),
                    Kind = StartupKind.StartupFolder,
                    AllUsers = all,
                    Location = env.Pretty(folder),
                    Command = cmd,
                    FilePath = file,
                    Enabled = StartupApproved.IsEnabled(raw),
                    DisabledAt = StartupApproved.DisabledAt(raw),
                    ApprovedValue = raw,
                    Slot = new ApprovedSlot(hive, StartupApproved.StartupFolder, fileName),
                };
                items.Add(exe != null ? WithProgram(item, exe, args) : file.EndsWith(".lnk", StringComparison.OrdinalIgnoreCase) ? item : WithProgram(item, file, null));
            }
        }

        int hiddenTasks = 0;
        progress?.Report(L.T("Reading scheduled tasks…"));
        try
        {
            var schtasks = Path.Combine(env.Windows, "System32", "schtasks.exe");
            var r = await commands.RunAsync(schtasks, ["/query", "/xml"], TimeSpan.FromMinutes(1), ct);
            if (r.StdOut.Length == 0 && !r.Ok) problems.Add(L.T("Scheduled tasks could not be read."));
            foreach (var t in ScheduledTaskXml.Parse(r.StdOut))
            {
                if (!t.AtLogon && !t.AtBoot) continue;
                if (t.Path.StartsWith(@"\Microsoft\", StringComparison.OrdinalIgnoreCase)) { hiddenTasks++; continue; }
                var item = new StartupItem
                {
                    Id = StartupItem.MakeId(StartupKind.ScheduledTask, "tasks", t.Path),
                    Name = t.Path.TrimStart('\\'),
                    Kind = StartupKind.ScheduledTask,
                    AllUsers = t.UserId is "S-1-5-18" or "SYSTEM" or "S-1-5-19" or "S-1-5-20" || t.UserId?.StartsWith("S-1-5-32", StringComparison.Ordinal) == true,
                    Location = "Task Scheduler",
                    TaskPath = t.Path,
                    Enabled = t.Enabled,
                    Command = t.Command == null ? null : new CommandParts(t.Command, t.Arguments ?? "").Display,
                    Description = t.Description ?? (t.Author is { Length: > 0 } a ? "Created by " + a : null),
                    When = t.AtLogon && t.AtBoot ? "At sign-in and at startup" : t.AtLogon ? "At sign-in" : "At startup",
                };
                items.Add(t.Command == null ? item : WithProgram(item, Environment.ExpandEnvironmentVariables(t.Command), t.Arguments));
            }
        }
        catch (OperationCanceledException) { throw; }
        catch { problems.Add(L.T("Scheduled tasks could not be read.")); }

        int hiddenServices = 0;
        if (services != null)
        {
            progress?.Report(L.T("Reading services…"));
            try
            {
                foreach (var s in services.AutoStart())
                {
                    var cmd = CommandLine.Split(s.PathName);
                    var exe = cmd?.FileName;
                    var full = exe == null ? null : Environment.ExpandEnvironmentVariables(exe);
                    // Part of Windows: under C:\Windows, or Microsoft Defender (it updates itself into ProgramData).
                    bool windows = full != null && (PathUtil.IsSameOrInside(full, env.Windows)
                        || PathUtil.IsSameOrInside(full, Path.Combine(env.ProgramData, "Microsoft", "Windows Defender"))
                        || PathUtil.IsSameOrInside(full, Path.Combine(env.ProgramFiles, "Windows Defender")));
                    if (windows) { hiddenServices++; continue; }
                    var item = new StartupItem
                    {
                        Id = StartupItem.MakeId(StartupKind.Service, "services", s.Name),
                        Name = s.DisplayName.Length > 0 ? s.DisplayName : s.Name,
                        Kind = StartupKind.Service,
                        AllUsers = true,
                        Location = "Services",
                        ServiceName = s.Name,
                        StartMode = s.StartMode,
                        DelayedStart = s.DelayedStart,
                        Enabled = s.StartMode.Equals("Auto", StringComparison.OrdinalIgnoreCase),
                        Command = s.PathName,
                        Description = s.Description,
                        When = s.DelayedStart ? "Automatic (delayed start)" : "Automatic",
                    };
                    items.Add(exe == null ? item : WithProgram(item, Environment.ExpandEnvironmentVariables(exe), cmd!.Arguments));
                }
            }
            catch (Exception) { problems.Add(L.T("Services could not be read.")); }
        }
        return new StartupScanResult(items, hiddenTasks, hiddenServices, problems);
    }

    StartupItem FromCommand(StartupItem item)
    {
        var cmd = CommandLine.Split(Environment.ExpandEnvironmentVariables(item.Command ?? ""));
        return cmd == null ? item : WithProgram(item, cmd.FileName, cmd.Arguments);
    }

    StartupItem WithProgram(StartupItem item, string exe, string? args)
    {
        var program = ProgramPath(exe, args);
        var exists = program != null && Path.IsPathFullyQualified(program) ? FileProbe.Exists(program) : null;
        bool missing = exists == false && DriveReady(program!);
        var sig = exists == true ? Sig(program!) : SignatureInfo.Unknown;
        return item with { Executable = program ?? exe, Arguments = string.IsNullOrWhiteSpace(args) ? null : args, ProgramMissing = missing, Signature = sig };
    }

    /// <summary>The file that really runs: the program itself, or the DLL for rundll32.</summary>
    string? ProgramPath(string exe, string? args)
    {
        var name = Path.GetFileName(exe);
        if (name.Equals("rundll32.exe", StringComparison.OrdinalIgnoreCase) || name.Equals("rundll32", StringComparison.OrdinalIgnoreCase))
        {
            var dll = (args ?? "").Split(',')[0].Trim().Trim('"');
            if (dll.Length > 0) return Path.IsPathFullyQualified(dll) ? dll : Resolve(dll);
        }
        return Path.IsPathFullyQualified(exe) ? exe : Resolve(exe);
    }

    string? Resolve(string name)
    {
        if (name.Contains('\\') || name.Contains('/')) return null;
        foreach (var dir in new[] { Path.Combine(env.Windows, "System32"), env.Windows })
        {
            var p = Path.Combine(dir, name);
            if (File.Exists(p)) return p;
            if (!name.Contains('.') && File.Exists(p + ".exe")) return p + ".exe";
        }
        return null; // somewhere on PATH: not provably missing
    }

    static bool DriveReady(string path)
    {
        var root = Path.GetPathRoot(path);
        return root != null && Directory.Exists(root);
    }

    SignatureInfo Sig(string path)
    {
        lock (_sigCache)
        {
            if (_sigCache.TryGetValue(path, out var s)) return s;
        }
        SignatureInfo r;
        try { r = signatures.Check(path); } catch { r = SignatureInfo.Unknown; }
        lock (_sigCache) _sigCache[path] = r;
        return r;
    }
}

/// <summary>One on/off change of a StartupApproved value, with what was there before (for Undo).</summary>
public sealed record ToggleChange(string ItemId, string ItemName, ApprovedSlot Slot, byte[]? Previous, byte[] Next, bool Enable);

public static class StartupToggle
{
    public static ToggleChange? Plan(StartupItem item, bool enable, DateTimeOffset? now = null)
    {
        if (item.Slot == null || item.Kind is not (StartupKind.RunKey or StartupKind.StartupFolder)) return null;
        return new ToggleChange(item.Id, item.Name, item.Slot, item.ApprovedValue?.ToArray(), StartupApproved.Encode(enable, now), enable);
    }

    static RegView ViewFor(ApprovedSlot s) => s.Hive == RegHive.LocalMachine ? RegView.Registry64 : RegView.Default;

    public static void Apply(IRegistryWriter writer, ToggleChange c) =>
        writer.SetBinary(c.Slot.Hive, c.Slot.KeyPath, c.Slot.ValueName, c.Next, ViewFor(c.Slot));

    /// <summary>Puts the previous value back exactly (or removes it if there was none).</summary>
    public static void Revert(IRegistryWriter writer, ToggleChange c)
    {
        if (c.Previous == null) writer.DeleteValue(c.Slot.Hive, c.Slot.KeyPath, c.Slot.ValueName, ViewFor(c.Slot));
        else writer.SetBinary(c.Slot.Hive, c.Slot.KeyPath, c.Slot.ValueName, c.Previous, ViewFor(c.Slot));
    }

    /// <summary>"base64" or "-" (no value), for remembering the previous state between runs.</summary>
    public static string EncodePrevious(byte[]? previous) => previous == null ? "-" : Convert.ToBase64String(previous);
    public static byte[]? DecodePrevious(string s) => s == "-" ? null : Convert.FromBase64String(s);
}
