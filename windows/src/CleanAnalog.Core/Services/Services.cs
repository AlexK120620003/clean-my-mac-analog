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
        new("sc-config", Sys("sc.exe"), "config", CheckServiceName(serviceName), "start=", startType is "auto" or "demand" or "disabled" ? startType : throw new ArgumentException("start type"));
    public static PrivilegedCommand RebuildSearchIndex() =>
        new("search-rebuild", Sys("WindowsPowerShell\\v1.0\\powershell.exe"), "-NoProfile", "-NonInteractive", "-Command",
            "Stop-Service WSearch -Force; Remove-Item -Force 'C:\\ProgramData\\Microsoft\\Search\\Data\\Applications\\Windows\\Windows.edb' -ErrorAction SilentlyContinue; Start-Service WSearch");
    public static PrivilegedCommand ClearWindowsUpdateCache() =>
        new("wu-cache", Sys("WindowsPowerShell\\v1.0\\powershell.exe"), "-NoProfile", "-NonInteractive", "-Command",
            "Stop-Service wuauserv -Force; Get-ChildItem 'C:\\Windows\\SoftwareDistribution\\Download' -Force | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue; Start-Service wuauserv");
    public static PrivilegedCommand DeleteDeliveryOptimizationCache() =>
        new("do-cache", Sys("WindowsPowerShell\\v1.0\\powershell.exe"), "-NoProfile", "-NonInteractive", "-Command", "Delete-DeliveryOptimizationCache -Force");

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
