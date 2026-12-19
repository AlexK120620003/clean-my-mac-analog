namespace CleanAnalog.Core.Services;

/// <summary>Names of running processes (lower-case, with ".exe"). Used by "skip if running" rules.</summary>
public interface IProcessNames
{
    IReadOnlySet<string> Running();
}

public sealed class StaticProcessNames(params string[] names) : IProcessNames
{
    readonly HashSet<string> _set = names.Select(n => n.ToLowerInvariant()).ToHashSet();
    public IReadOnlySet<string> Running() => _set;
}

/// <summary>Runs one external command and returns its output. Every module that shells out goes through this.</summary>
public interface ICommandRunner
{
    Task<CommandResult> RunAsync(string fileName, IReadOnlyList<string> args, TimeSpan? timeout = null, CancellationToken ct = default);
}

public sealed record CommandResult(int ExitCode, string StdOut, string StdErr, bool TimedOut = false)
{
    public bool Ok => ExitCode == 0 && !TimedOut;
}

/// <summary>
/// Runs a task from the fixed privileged list in an elevated helper (UAC prompt per task).
/// Arguments never come from free text in the UI.
/// </summary>
public interface IElevatedRunner
{
    Task<CommandResult> RunAsync(PrivilegedCommand command, CancellationToken ct = default);
}

/// <summary>The closed list of commands that may run as administrator. Built only by the factories below.</summary>
public sealed record PrivilegedCommand
{
    public string Id { get; }
    public string FileName { get; }
    public IReadOnlyList<string> Args { get; }
    public string Display => FileName + " " + string.Join(' ', Args.Select(a => a.Contains(' ') ? $"\"{a}\"" : a));

    PrivilegedCommand(string id, string fileName, params string[] args) { Id = id; FileName = fileName; Args = args; }

    static string Sys(string exe) => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), exe);

    public static PrivilegedCommand DeleteOldestShadowCopy(char drive) =>
        new("vss-delete-oldest", Sys("vssadmin.exe"), "delete", "shadows", $"/for={CheckDrive(drive)}:", "/oldest", "/quiet");
    public static PrivilegedCommand DeleteAllShadowCopies(char drive) =>
        new("vss-delete-all", Sys("vssadmin.exe"), "delete", "shadows", $"/for={CheckDrive(drive)}:", "/all", "/quiet");
    public static PrivilegedCommand ComponentCleanup() =>
        new("dism-component-cleanup", Sys("Dism.exe"), "/Online", "/Cleanup-Image", "/StartComponentCleanup");
    public static PrivilegedCommand SfcScan() => new("sfc", Sys("sfc.exe"), "/scannow");
    public static PrivilegedCommand DismRestoreHealth() =>
        new("dism-restore-health", Sys("Dism.exe"), "/Online", "/Cleanup-Image", "/RestoreHealth");
    public static PrivilegedCommand ChkdskScan(char drive) => new("chkdsk-scan", Sys("chkdsk.exe"), $"{CheckDrive(drive)}:", "/scan");
    public static PrivilegedCommand Optimize(char drive) => new("defrag-optimize", Sys("defrag.exe"), $"{CheckDrive(drive)}:", "/O");
    public static PrivilegedCommand WinsockReset() => new("winsock-reset", Sys("netsh.exe"), "winsock", "reset");
    public static PrivilegedCommand IpReset() => new("ip-reset", Sys("netsh.exe"), "int", "ip", "reset");
    public static PrivilegedCommand ResetProfilePermissions(string profile) =>
        new("icacls-reset", Sys("icacls.exe"), CheckProfile(profile), "/reset", "/t", "/c", "/q");
    public static PrivilegedCommand CleanMgrSageRun(int n) => new("cleanmgr", Sys("cleanmgr.exe"), $"/sagerun:{Math.Clamp(n, 0, 65535)}");
    public static PrivilegedCommand ForgetWifiAllUsers(string ssid) =>
        new("wlan-delete", Sys("netsh.exe"), "wlan", "delete", "profile", $"name={CheckSsid(ssid)}");
    public static PrivilegedCommand SetServiceStartType(string serviceName, string startType) =>
        new("sc-config", Sys("sc.exe"), "config", CheckServiceName(serviceName), "start=", startType is "auto" or "delayed-auto" or "demand" or "disabled" ? startType : throw new ArgumentException("start type"));
    public static PrivilegedCommand RebuildSearchIndex() =>
        new("search-rebuild", Sys("WindowsPowerShell\\v1.0\\powershell.exe"), "-NoProfile", "-NonInteractive", "-Command",
            "Stop-Service WSearch -Force; Remove-Item -Force 'C:\\ProgramData\\Microsoft\\Search\\Data\\Applications\\Windows\\Windows.edb' -ErrorAction SilentlyContinue; Start-Service WSearch");
    public static PrivilegedCommand ClearWindowsUpdateCache() =>
        new("wu-cache", Sys("WindowsPowerShell\\v1.0\\powershell.exe"), "-NoProfile", "-NonInteractive", "-Command",
            "Stop-Service wuauserv -Force; Get-ChildItem 'C:\\Windows\\SoftwareDistribution\\Download' -Force | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue; Start-Service wuauserv");
    public static PrivilegedCommand DeleteDeliveryOptimizationCache() =>
        new("do-cache", Sys("WindowsPowerShell\\v1.0\\powershell.exe"), "-NoProfile", "-NonInteractive", "-Command", "Delete-DeliveryOptimizationCache -Force");

    // ----- Uninstaller trace removal (each one validated; data comes from a reviewed trace, never free text) -----

    static string Ps() => Sys("WindowsPowerShell\\v1.0\\powershell.exe");

    /// <summary>reg import of a .reg file CleanAnalog wrote (a backup, or [-key] deletions that passed RegistryProtection).</summary>
    public static PrivilegedCommand RegImport(string regFile) =>
        new("reg-import", Sys("reg.exe"), "import", CheckFile(regFile, ".reg"), "/reg:64");

    /// <summary>Stops a service and deletes it.</summary>
    public static PrivilegedCommand ServiceRemove(string serviceName)
    {
        var n = CheckServiceName(serviceName);
        return new("service-remove", Ps(), "-NoProfile", "-NonInteractive", "-Command",
            $"Stop-Service -Name '{n}' -Force -ErrorAction SilentlyContinue; & sc.exe delete '{n}'; exit $LASTEXITCODE");
    }

    /// <summary>Recreates a removed service (Undo).</summary>
    public static PrivilegedCommand ServiceCreate(string serviceName, string binaryPath, string startType, string displayName)
    {
        var n = CheckServiceName(serviceName);
        var st = startType switch { "Auto" or "Automatic" => "Automatic", "Manual" or "Demand" => "Manual", "Disabled" => "Disabled", _ => throw new ArgumentException("start type") };
        return new("service-create", Ps(), "-NoProfile", "-NonInteractive", "-Command",
            $"New-Service -Name '{n}' -BinaryPathName '{CheckText(binaryPath, 2048)}' -DisplayName '{CheckText(displayName.Length == 0 ? n : displayName, 256)}' -StartupType {st} | Out-Null");
    }

    public static PrivilegedCommand TaskDelete(string taskPath) =>
        new("task-delete", Sys("schtasks.exe"), "/delete", "/tn", CheckTaskPath(taskPath), "/f");

    /// <summary>Recreates a removed task from its saved XML (Undo).</summary>
    public static PrivilegedCommand TaskCreateFromXml(string taskPath, string xmlFile) =>
        new("task-create", Sys("schtasks.exe"), "/create", "/tn", CheckTaskPath(taskPath), "/xml", CheckFile(xmlFile, ".xml"), "/f");

    public static PrivilegedCommand FirewallRuleRemove(string ruleId) =>
        new("firewall-remove", Ps(), "-NoProfile", "-NonInteractive", "-Command",
            $"Remove-NetFirewallRule -Name '{CheckText(ruleId, 512)}' -ErrorAction Stop");

    /// <summary>Re-adds a removed rule for one program (Undo).</summary>
    public static PrivilegedCommand FirewallRuleAdd(string displayName, string direction, string action, string program, string? protocol, string? localPorts)
    {
        var dir = direction.Equals("Out", StringComparison.OrdinalIgnoreCase) ? "Outbound" : direction.Equals("In", StringComparison.OrdinalIgnoreCase) ? "Inbound" : throw new ArgumentException("direction");
        var act = action.Equals("Block", StringComparison.OrdinalIgnoreCase) ? "Block" : action.Equals("Allow", StringComparison.OrdinalIgnoreCase) ? "Allow" : throw new ArgumentException("action");
        if (!Path.IsPathFullyQualified(program)) throw new ArgumentException("program");
        var cmd = $"New-NetFirewallRule -DisplayName '{CheckText(displayName, 256)}' -Direction {dir} -Action {act} -Program '{CheckText(program, 1024)}'";
        if (protocol is { Length: > 0 })
        {
            if (!(protocol is "TCP" or "UDP" or "Any" || protocol.All(char.IsAsciiDigit))) throw new ArgumentException("protocol");
            cmd += " -Protocol " + protocol;
            if (localPorts is { Length: > 0 })
            {
                if (localPorts.Any(c => !(char.IsAsciiDigit(c) || c is ',' or '-'))) throw new ArgumentException("ports");
                cmd += " -LocalPort " + localPorts;
            }
        }
        return new("firewall-add", Ps(), "-NoProfile", "-NonInteractive", "-Command", cmd + " | Out-Null");
    }

    /// <summary>Moves a program's own folder under Program Files to the Recycle Bin (it needs administrator rights).</summary>
    public static PrivilegedCommand RecycleProgramFolder(string folder) =>
        new("recycle-program-folder", Ps(), "-NoProfile", "-NonInteractive", "-Command",
            "Add-Type -AssemblyName Microsoft.VisualBasic; [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory('" + CheckProgramFolder(folder) +
            "', 'OnlyErrorDialogs', 'SendToRecycleBin')");

    // ----- Uninstaller: CleanAnalog's own helper (Install Tracker v2, deletion at restart) -----

    /// <summary>
    /// Starts Install Tracker v2 (event tracing of a setup). Only CleanAnalog.Tracer.exe next to
    /// CleanAnalog.exe, writing a .jsonl log inside CleanAnalog's data folder; it stops on the named
    /// event, when the setup's processes end, or when <paramref name="appPid"/> exits.
    /// </summary>
    public static PrivilegedCommand StartInstallTracer(string tracerExe, string outputFile, string stopEventName, string userSid, int appPid) =>
        new("install-tracer", Apps.HelperArgs.CheckExe(tracerExe, AppContext.BaseDirectory), "trace",
            "--out", Apps.HelperArgs.CheckDataFile(outputFile, Apps.HelperArgs.DefaultDataDir, ".jsonl"),
            "--stop", Apps.HelperArgs.CheckEventName(stopEventName), "--sid", Apps.HelperArgs.CheckSid(userSid),
            "--app-pid", Apps.HelperArgs.CheckPid(appPid).ToString(System.Globalization.CultureInfo.InvariantCulture));

    /// <summary>Schedules the files in a list CleanAnalog wrote for deletion at the next restart (MoveFileEx). Permanent.</summary>
    public static PrivilegedCommand ScheduleDeleteAtRestart(string helperExe, string listFile) =>
        new("reboot-delete-add", Apps.HelperArgs.CheckExe(helperExe, AppContext.BaseDirectory), "pending-add",
            "--list", Apps.HelperArgs.CheckDataFile(listFile, Apps.HelperArgs.DefaultDataDir, ".json"));

    /// <summary>Removes only those entries from PendingFileRenameOperations again.</summary>
    public static PrivilegedCommand CancelDeleteAtRestart(string helperExe, string listFile) =>
        new("reboot-delete-cancel", Apps.HelperArgs.CheckExe(helperExe, AppContext.BaseDirectory), "pending-remove",
            "--list", Apps.HelperArgs.CheckDataFile(listFile, Apps.HelperArgs.DefaultDataDir, ".json"));

    /// <summary>A file CleanAnalog wrote: fully qualified, the right extension, no quotes.</summary>
    static string CheckFile(string p, string ext)
    {
        if (!Path.IsPathFullyQualified(p) || p.Contains('"') || p.Contains("..") || p.Any(char.IsControl)
            || !p.EndsWith(ext, StringComparison.OrdinalIgnoreCase)) throw new ArgumentException("Bad file");
        return p;
    }

    /// <summary>Text placed inside a single-quoted PowerShell string.</summary>
    static string CheckText(string s, int max)
    {
        if (s.Length is < 1 || s.Length > max || s.Contains('\'') || s.Contains('\u2018') || s.Contains('\u2019') || s.Any(char.IsControl))
            throw new ArgumentException("Bad text");
        return s;
    }

    static string CheckTaskPath(string t)
    {
        if (!t.StartsWith('\\') || t.Length > 260 || t.Contains('"') || t.Contains("..") || t.Any(char.IsControl)
            || t.StartsWith("\\Microsoft\\", StringComparison.OrdinalIgnoreCase)) throw new ArgumentException("Bad task");
        return t;
    }

    static string CheckProgramFolder(string f)
    {
        var p = CheckText(f.TrimEnd('\\'), 1024);
        if (!Path.IsPathFullyQualified(p) || p.Contains("..") || p.Contains('"')) throw new ArgumentException("Bad folder");
        var roots = new[] { Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86) }
            .Where(r => r.Length > 3).Select(r => r.TrimEnd('\\') + "\\");
        var root = roots.FirstOrDefault(r => p.StartsWith(r, StringComparison.OrdinalIgnoreCase) && p.Length > r.Length)
                   ?? throw new ArgumentException("Not under Program Files");
        var top = p[root.Length..].Split('\\')[0];
        if (top.Equals("Common Files", StringComparison.OrdinalIgnoreCase) || top.Equals("WindowsApps", StringComparison.OrdinalIgnoreCase)
            || top.StartsWith("Microsoft", StringComparison.OrdinalIgnoreCase) || top.StartsWith("Windows", StringComparison.OrdinalIgnoreCase)
            || top.Equals("ModifiableWindowsApps", StringComparison.OrdinalIgnoreCase) || top.Equals("dotnet", StringComparison.OrdinalIgnoreCase))
            throw new ArgumentException("A shared folder");
        return p;
    }

    static char CheckDrive(char d) => char.IsAsciiLetter(d) ? char.ToUpperInvariant(d) : throw new ArgumentException("Bad drive letter");

    /// <summary>SSID: 1..32 bytes, no control characters, no quotes.</summary>
    public static string CheckSsid(string ssid)
    {
        var bytes = System.Text.Encoding.UTF8.GetByteCount(ssid);
        if (bytes is < 1 or > 32 || ssid.Any(c => char.IsControl(c) || c == '"')) throw new ArgumentException("Bad network name");
        return ssid;
    }

    static string CheckServiceName(string s)
    {
        if (s.Length is < 1 or > 256 || s.Any(c => !(char.IsLetterOrDigit(c) || c is '_' or '-' or '.' or '$'))) throw new ArgumentException("Bad service name");
        return s;
    }

    static string CheckProfile(string p)
    {
        if (!Path.IsPathFullyQualified(p) || p.Contains('"') || p.Contains("..")) throw new ArgumentException("Bad profile path");
        return p;
    }
}
