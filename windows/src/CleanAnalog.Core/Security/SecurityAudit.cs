using CleanAnalog.Core.Format;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Paths;

namespace CleanAnalog.Core.Security;

/// <summary>Raw answers from Windows. Null means "could not be read" and is never shown as On.</summary>
public sealed record SecurityFacts
{
    // Microsoft Defender (WMI root\Microsoft\Windows\Defender, MSFT_MpComputerStatus)
    public bool? DefenderServiceEnabled { get; init; }
    public bool? DefenderAntivirusEnabled { get; init; }
    public bool? DefenderRealTime { get; init; }
    public int? DefenderSignatureAgeDays { get; init; }
    public bool? DefenderTamperProtection { get; init; }
    /// <summary>Other antivirus products registered with Security Center (root\SecurityCenter2), with an "enabled" flag.</summary>
    public IReadOnlyList<(string Name, bool Enabled)> OtherAntivirus { get; init; } = [];

    /// <summary>Firewall profiles: Domain, Private, Public → EnableFirewall.</summary>
    public IReadOnlyDictionary<string, bool?> Firewall { get; init; } = new Dictionary<string, bool?>();

    // UAC (HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System)
    public int? UacEnableLua { get; init; }
    public int? UacConsentPromptBehaviorAdmin { get; init; }
    public int? UacPromptOnSecureDesktop { get; init; }

    /// <summary>System drive BitLocker protection status: 1 = on, 0 = off, 2 = unknown/locked. Null: not readable (needs admin).</summary>
    public int? BitLockerProtection { get; init; }
    /// <summary>Shell's view of BitLocker on the system drive when WMI is not readable.</summary>
    public string? BitLockerShellState { get; init; }

    // SmartScreen
    /// <summary>HKLM\...\Explorer\SmartScreenEnabled: "Off", "Warn", "RequireAdmin".</summary>
    public string? SmartScreenExplorer { get; init; }
    /// <summary>HKLM\SOFTWARE\Policies\Microsoft\Windows\System\EnableSmartScreen (policy).</summary>
    public int? SmartScreenPolicy { get; init; }

    /// <summary>Most recent installed update (Win32_QuickFixEngineering.InstalledOn).</summary>
    public DateTimeOffset? LastUpdateInstalled { get; init; }
    /// <summary>HKLM\SYSTEM\CurrentControlSet\Control\SecureBoot\State\UEFISecureBootEnabled.</summary>
    public int? SecureBoot { get; init; }
    /// <summary>HVCI: ...\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity\Enabled.</summary>
    public int? MemoryIntegrity { get; init; }
}

public enum CheckStatus { On, Off, Unknown }

public sealed record SecurityCheck(string Id, string Title, CheckStatus Status, string Summary, string Explanation, string FixLabel, string FixUri)
{
    public string StatusLabel => L.T(Status switch { CheckStatus.On => "On", CheckStatus.Off => "Off", _ => "Unknown" });
}

/// <summary>Turns <see cref="SecurityFacts"/> into the protection checks on the Security screen. Pure logic.</summary>
public static class SecurityEvaluator
{
    public const string Disclaimer = "This is an audit, not an antivirus. Windows already runs Microsoft Defender; this screen shows how protection is set up and what starts by itself.";

    public static IReadOnlyList<SecurityCheck> Evaluate(SecurityFacts f, DateTimeOffset? now = null)
    {
        var n = now ?? DateTimeOffset.Now;
        return [Antivirus(f), Firewall(f), Uac(f), BitLocker(f), SmartScreen(f), Updates(f, n), SecureBoot(f), MemoryIntegrity(f)];
    }

    /// <summary>A check in the UI language. Summaries are translated where they are made (some have values).</summary>
    static SecurityCheck C(string id, string title, CheckStatus status, string summary, string why, string fix, string uri) =>
        new(id, L.T(title), status, summary, L.T(why), L.T(fix), uri);

    static SecurityCheck Antivirus(SecurityFacts f)
    {
        const string title = "Virus protection";
        const string why = "Real-time protection scans files as they arrive. Without it, a downloaded file can run before anything checks it.";
        const string uri = "windowsdefender://threat";
        var other = f.OtherAntivirus.Where(a => a.Enabled && !a.Name.Contains("Defender", StringComparison.OrdinalIgnoreCase)).Select(a => a.Name).ToList();
        if (other.Count > 0)
            return C("antivirus", title, CheckStatus.On, L.F("{0} is protecting this PC.", string.Join(", ", other)), why, "Open Windows Security", uri);
        if (f.DefenderRealTime == true && f.DefenderAntivirusEnabled != false)
        {
            if (f.DefenderSignatureAgeDays is > 7)
                return C("antivirus", title, CheckStatus.Off, L.F("Microsoft Defender is on, but its definitions are {0} old.", Fmt.Count(f.DefenderSignatureAgeDays.Value, "day")), why, "Check for updates", uri);
            var age = f.DefenderSignatureAgeDays is { } d ? " " + (d == 0 ? L.T("Definitions are from today.") : L.F("Definitions are {0} old.", Fmt.Count(d, "day"))) : "";
            return C("antivirus", title, CheckStatus.On, L.T("Microsoft Defender real-time protection is on.") + age, why, "Open Windows Security", uri);
        }
        if (f.DefenderRealTime == false || f.DefenderAntivirusEnabled == false || f.DefenderServiceEnabled == false)
            return C("antivirus", title, CheckStatus.Off, L.T("Microsoft Defender real-time protection is off, and no other antivirus is registered."), why, "Turn it on", uri);
        return C("antivirus", title, CheckStatus.Unknown, L.T("Windows did not report the antivirus status."), why, "Open Windows Security", uri);
    }

    static SecurityCheck Firewall(SecurityFacts f)
    {
        const string why = "The firewall blocks incoming connections nobody asked for, for example on public Wi-Fi.";
        const string uri = "windowsdefender://network";
        if (f.Firewall.Count == 0 || f.Firewall.Values.All(v => v == null))
            return C("firewall", "Firewall", CheckStatus.Unknown, L.T("Windows did not report the firewall state."), why, "Open firewall settings", uri);
        var off = f.Firewall.Where(kv => kv.Value == false).Select(kv => kv.Key).ToList();
        if (off.Count > 0)
            return C("firewall", "Firewall", CheckStatus.Off, L.F("Off for {0} networks.", string.Join($" {L.T("and")} ", off.Select(o => L.T(o.ToLowerInvariant())))), why, "Turn it on", uri);
        if (f.Firewall.Values.Any(v => v == null))
            return C("firewall", "Firewall", CheckStatus.Unknown, L.T("On for some networks; the rest could not be read."), why, "Open firewall settings", uri);
        return C("firewall", "Firewall", CheckStatus.On, L.T("On for domain, private and public networks."), why, "Open firewall settings", uri);
    }

    static SecurityCheck Uac(SecurityFacts f)
    {
        const string title = "User Account Control";
        const string why = "UAC asks before a program gets administrator rights, so nothing changes the system silently.";
        if (f.UacEnableLua == 0)
            return C("uac", title, CheckStatus.Off, L.T("UAC is turned off: every program runs with full rights without asking."), why, "Change UAC settings", "useraccountcontrolsettings");
        if (f.UacEnableLua == null)
            return C("uac", title, CheckStatus.Unknown, L.T("The UAC setting could not be read."), why, "Change UAC settings", "useraccountcontrolsettings");
        if (f.UacConsentPromptBehaviorAdmin == 0)
            return C("uac", title, CheckStatus.Off, L.T("Set to never notify: programs get administrator rights without asking."), why, "Change UAC settings", "useraccountcontrolsettings");
        if (f.UacPromptOnSecureDesktop == 0)
            return C("uac", title, CheckStatus.On, L.T("On, but the prompt does not dim the desktop, so other programs could click it."), why, "Change UAC settings", "useraccountcontrolsettings");
        return C("uac", title, CheckStatus.On, L.T("On: Windows asks before programs make changes."), why, "Change UAC settings", "useraccountcontrolsettings");
    }

    static SecurityCheck BitLocker(SecurityFacts f)
    {
        const string title = "Drive encryption";
        const string why = "BitLocker or device encryption keeps your files unreadable if the PC or its drive is stolen.";
        const string uri = "ms-settings:deviceencryption";
        if (f.BitLockerProtection == 1)
            return C("bitlocker", title, CheckStatus.On, L.T("The system drive is encrypted with BitLocker."), why, "Open encryption settings", uri);
        if (f.BitLockerProtection == 0)
            return C("bitlocker", title, CheckStatus.Off, L.T("The system drive is not encrypted."), why, "Turn on encryption", uri);
        var shell = f.BitLockerShellState;
        if (shell != null)
        {
            if (shell is "On") return C("bitlocker", title, CheckStatus.On, L.T("The system drive is encrypted with BitLocker."), why, "Open encryption settings", uri);
            if (shell is "Off") return C("bitlocker", title, CheckStatus.Off, L.T("The system drive is not encrypted."), why, "Turn on encryption", uri);
            if (shell is "Encrypting") return C("bitlocker", title, CheckStatus.On, L.T("Encryption of the system drive is in progress."), why, "Open encryption settings", uri);
            if (shell is "Suspended") return C("bitlocker", title, CheckStatus.Off, L.T("BitLocker is suspended on the system drive: data is readable until it resumes."), why, "Resume protection", uri);
            return C("bitlocker", title, CheckStatus.Unknown, L.F("Windows reported \"{0}\".", shell), why, "Open encryption settings", uri);
        }
        return C("bitlocker", title, CheckStatus.Unknown, L.T("Windows did not say whether the system drive is encrypted. Reading it needs administrator rights on some PCs."), why, "Open encryption settings", uri);
    }

    static SecurityCheck SmartScreen(SecurityFacts f)
    {
        const string title = "SmartScreen";
        const string why = "SmartScreen warns before you run an unknown program downloaded from the internet.";
        const string uri = "windowsdefender://appbrowser";
        if (f.SmartScreenPolicy == 0) return C("smartscreen", title, CheckStatus.Off, L.T("Turned off by a policy on this PC."), why, "Open app and browser control", uri);
        if (f.SmartScreenPolicy == 1) return C("smartscreen", title, CheckStatus.On, L.T("Turned on by a policy on this PC."), why, "Open app and browser control", uri);
        return f.SmartScreenExplorer switch
        {
            "Off" => C("smartscreen", title, CheckStatus.Off, L.T("Checking apps and files is off."), why, "Turn it on", uri),
            "Warn" or "Prompt" => C("smartscreen", title, CheckStatus.On, L.T("Warns before running unknown apps and files."), why, "Open app and browser control", uri),
            "RequireAdmin" or "Block" => C("smartscreen", title, CheckStatus.On, L.T("Blocks unknown apps unless an administrator allows them."), why, "Open app and browser control", uri),
            // Missing value: Windows uses its default (Warn) on current versions.
            null => C("smartscreen", title, CheckStatus.On, L.T("Uses the Windows default: warns before running unknown apps."), why, "Open app and browser control", uri),
            var other => C("smartscreen", title, CheckStatus.Unknown, L.F("Windows reported \"{0}\".", other), why, "Open app and browser control", uri),
        };
    }

    static SecurityCheck Updates(SecurityFacts f, DateTimeOffset now)
    {
        const string title = "Windows Update";
        const string why = "Updates fix security holes that attackers already know about. More than a month without one means the PC is missing fixes.";
        const string uri = "ms-settings:windowsupdate";
        if (f.LastUpdateInstalled is not { } last)
            return C("updates", title, CheckStatus.Unknown, L.T("Windows did not say when it last installed an update."), why, "Open Windows Update", uri);
        var days = (int)Math.Max(0, (now - last).TotalDays);
        var when = days == 0 ? L.T("The last update was installed today.") : days == 1 ? L.T("The last update was installed yesterday.")
            : L.F("The last update was installed {0} ago.", Fmt.Count(days, "day"));
        if (days > 45)
            return C("updates", title, CheckStatus.Off, when, why, "Check for updates", uri);
        return C("updates", title, CheckStatus.On, when, why, "Open Windows Update", uri);
    }

    static SecurityCheck SecureBoot(SecurityFacts f)
    {
        const string title = "Secure Boot";
        const string why = "Secure Boot lets only signed code start before Windows, which stops boot-level malware.";
        const string uri = "ms-settings:recovery";
        return f.SecureBoot switch
        {
            1 => C("secureboot", title, CheckStatus.On, L.T("On: only trusted code starts before Windows."), why, "How to change it", uri),
            0 => C("secureboot", title, CheckStatus.Off, L.T("Off. It is turned on in the PC's firmware (UEFI) settings."), why, "Open recovery options", uri),
            _ => C("secureboot", title, CheckStatus.Unknown, L.T("Not reported. The PC may start in legacy BIOS mode."), why, "Open recovery options", uri),
        };
    }

    static SecurityCheck MemoryIntegrity(SecurityFacts f)
    {
        const string title = "Memory integrity";
        const string why = "Memory integrity (Core isolation) keeps malicious drivers from loading into the most protected part of Windows.";
        const string uri = "windowsdefender://coreisolation";
        return f.MemoryIntegrity switch
        {
            1 => C("hvci", title, CheckStatus.On, L.T("On."), why, "Open Core isolation", uri),
            0 => C("hvci", title, CheckStatus.Off, L.T("Off. Some older drivers block it; Windows Security shows which."), why, "Open Core isolation", uri),
            _ => C("hvci", title, CheckStatus.Off, L.T("Not turned on."), why, "Open Core isolation", uri),
        };
    }
}

// ---------------- Persistence audit ----------------

public enum AutorunSource { RunKey, RunOnceKey, StartupFolder, Winlogon, ImageFileExecutionOptions, AppInitDlls, BrowserPolicy, ScheduledTask, Service }

/// <summary>Something set up to start by itself.</summary>
public sealed record AutorunEntry
{
    public required AutorunSource Source { get; init; }
    public required string Name { get; init; }
    /// <summary>Where it is registered ("HKCU\...\Run", a folder, a policy key).</summary>
    public required string Location { get; init; }
    public string? Command { get; init; }
    /// <summary>The program the command starts (resolved from the command line).</summary>
    public string? Program { get; init; }
    public bool? ProgramExists { get; init; }
    /// <summary>Authenticode result: null when not checked.</summary>
    public SignatureInfo? Signature { get; init; }
    /// <summary>Set by <see cref="PersistenceAudit"/>: why it is worth a look. Null = fine.</summary>
    public string? Concern { get; init; }
    public string? Note { get; init; }
}

public sealed record SignatureInfo(bool Signed, bool Valid, string? Signer);

public interface ISignatureChecker
{
    SignatureInfo? Check(string path);
}

/// <summary>Reads Run keys, Startup folders, Winlogon, IFEO debuggers, AppInit_DLLs and forced browser extensions. Read-only.</summary>
public interface IAutorunSource
{
    IReadOnlyList<AutorunEntry> Read();
}

/// <summary>Flags autoruns that live in odd places or look like a script launcher. Pure logic.</summary>
public static class PersistenceAudit
{
    /// <summary>Default Winlogon values; anything else in Shell/Userinit deserves a look.</summary>
    public static bool IsDefaultWinlogon(string name, string? value)
    {
        var v = (value ?? "").Trim().TrimEnd(',').Trim().ToLowerInvariant();
        return name.ToLowerInvariant() switch
        {
            "shell" => v is "explorer.exe" or "" || v.EndsWith("\\explorer.exe"),
            "userinit" => v.EndsWith("userinit.exe") && !v.Contains(','),
            _ => true,
        };
    }

    static readonly string[] ScriptHosts = ["wscript.exe", "cscript.exe", "mshta.exe", "regsvr32.exe", "rundll32.exe", "powershell.exe", "pwsh.exe", "cmd.exe", "bitsadmin.exe", "certutil.exe"];

    /// <summary>Program path from a command line: quoted first token, or the longest prefix ending in .exe.</summary>
    public static string? ProgramOf(string? command, Func<string, string?>? expandEnv = null)
    {
        if (string.IsNullOrWhiteSpace(command)) return null;
        var c = command.Trim();
        if (expandEnv != null) c = expandEnv(c) ?? c;
        if (c.StartsWith('"'))
        {
            var end = c.IndexOf('"', 1);
            return end > 1 ? c[1..end] : c.Trim('"');
        }
        var idx = c.IndexOf(".exe", StringComparison.OrdinalIgnoreCase);
        if (idx > 0) return c[..(idx + 4)];
        var space = c.IndexOf(' ');
        return space > 0 ? c[..space] : c;
    }

    public static IReadOnlyList<AutorunEntry> Evaluate(IEnumerable<AutorunEntry> entries, PathEnvironment env)
    {
        var result = new List<AutorunEntry>();
        foreach (var e in entries)
            result.Add(e with { Concern = ConcernOf(e, env) });
        return result.OrderBy(e => e.Concern == null).ThenBy(e => e.Source).ThenBy(e => e.Name, StringComparer.OrdinalIgnoreCase).ToList();
    }

    public static string? ConcernOf(AutorunEntry e, PathEnvironment env)
    {
        switch (e.Source)
        {
            case AutorunSource.Winlogon:
                return IsDefaultWinlogon(e.Name, e.Command) ? null : L.F("Winlogon {0} is not the Windows default. Malware uses it to start with every sign-in.", e.Name);
            case AutorunSource.ImageFileExecutionOptions:
                return L.T("A debugger is set for this program: starting it runs the debugger instead. Malware uses this to hijack programs.");
            case AutorunSource.AppInitDlls:
                return string.IsNullOrWhiteSpace(e.Command) ? null : L.T("AppInit_DLLs loads these libraries into every program. Rarely used by legitimate software today.");
            case AutorunSource.BrowserPolicy:
                return L.T("Installed by a policy, so it cannot be removed from the browser. Fine on a work PC; on a home PC, check where it came from.");
        }
        if (e.ProgramExists == false) return L.T("The program it starts is missing.");
        var program = e.Program ?? "";
        var exe = Path.GetFileName(program).ToLowerInvariant();
        var cmd = (e.Command ?? "").ToLowerInvariant();
        if (ScriptHosts.Contains(exe))
        {
            if (exe is "powershell.exe" or "pwsh.exe" && (cmd.Contains(" -enc") || cmd.Contains("-encodedcommand") || cmd.Contains("-w hidden") || cmd.Contains("-windowstyle hidden")))
                return L.T("Starts a hidden or encoded PowerShell command. Look at what it runs.");
            if (exe is "mshta.exe" || cmd.Contains("http://") || cmd.Contains("https://"))
                return L.T("Starts a script from the web or through a script host. Look at what it runs.");
            if (exe is "wscript.exe" or "cscript.exe" or "regsvr32.exe" or "bitsadmin.exe" or "certutil.exe")
                return L.F("Starts a script through {0}. Look at what it runs.", exe);
        }
        if (program.Length > 0 && Path.IsPathFullyQualified(program))
        {
            var odd = OddPlace(program, env);
            if (odd != null) return odd;
        }
        if (e.Signature is { Signed: false } && !InSystem(program, env)) return L.T("The program has no digital signature.");
        if (e.Signature is { Signed: true, Valid: false }) return L.T("The program's signature is not valid.");
        return null;
    }

    /// <summary>Programs that start themselves from temp, Downloads, the Recycle Bin, Public or straight from AppData are unusual.</summary>
    public static string? OddPlace(string program, PathEnvironment env)
    {
        var dir = Path.GetDirectoryName(program) ?? "";
        if (PathUtil.IsSameOrInside(program, env.Temp)) return L.T("Starts from the temp folder, where installers and malware unpack.");
        if (PathUtil.IsSameOrInside(program, env.Downloads)) return L.T("Starts from the Downloads folder.");
        if (program.Contains("\\$Recycle.Bin\\", StringComparison.OrdinalIgnoreCase)) return L.T("Starts from the Recycle Bin.");
        var publicDir = Path.Combine(Path.GetDirectoryName(env.UserProfile) ?? "", "Public");
        if (PathUtil.IsSameOrInside(program, publicDir)) return L.T("Starts from the Public folder, which every user can write to.");
        if (PathUtil.PathEquals(dir, env.RoamingAppData) || PathUtil.PathEquals(dir, env.LocalAppData) || PathUtil.PathEquals(dir, env.ProgramData))
            return L.T("Sits loose in AppData or ProgramData instead of in its own folder.");
        if (PathUtil.PathEquals(dir, env.UserProfile)) return L.T("Sits loose in your user folder.");
        return null;
    }

    static bool InSystem(string program, PathEnvironment env) =>
        program.Length > 0 && Path.IsPathFullyQualified(program) && PathUtil.IsSameOrInside(program, env.Windows);
}
