using System.Collections.ObjectModel;
using System.IO;
using System.Security.Cryptography;
using CleanAnalog.App.Modules.Common;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Models;
using CleanAnalog.Core.Paths;
using CleanAnalog.Core.Security;
using CleanAnalog.Platform.Security;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace CleanAnalog.App.Modules.Security;

public sealed class CheckRow(SecurityCheck c)
{
    public SecurityCheck Check { get; } = c;
    public string Title => Check.Title;
    public string Summary => Check.Summary;
    public string Explanation => Check.Explanation;
    public string FixLabel => Check.FixLabel;
    public string StatusLabel => Check.StatusLabel;
    public bool IsOn => Check.Status == CheckStatus.On;
    public bool IsOff => Check.Status == CheckStatus.Off;
    public bool IsUnknown => Check.Status == CheckStatus.Unknown;
    public string Glyph => Check.Status switch { CheckStatus.On => "\uE73E", CheckStatus.Off => "\uE7BA", _ => "\uE9CE" };
}

public sealed class AutorunRow(AutorunEntry e)
{
    public AutorunEntry Entry { get; } = e;
    public string Name => Entry.Name;
    public string Where => SourceLabel(Entry.Source) + " · " + Entry.Location;
    public string? Command => Entry.Command;
    public string? Concern => Entry.Concern;
    public bool HasConcern => Entry.Concern != null;
    public string Signature => Entry.Signature switch
    {
        null => Entry.Program == null ? "" : "Signature not checked",
        { Signed: false } => "Not signed",
        { Valid: false } => "Signature not valid" + (Entry.Signature.Signer is { } s ? $" ({s})" : ""),
        { Signer: { } s } => "Signed by " + s,
        _ => "Signed",
    };
    public bool CanCheckOnline => Entry.Program != null && Entry.ProgramExists != false;
    public bool CanReveal => Entry.Program != null && Entry.ProgramExists != false;

    public static string SourceLabel(AutorunSource s) => s switch
    {
        AutorunSource.RunKey => "Run key",
        AutorunSource.RunOnceKey => "Runs once",
        AutorunSource.StartupFolder => "Startup folder",
        AutorunSource.Winlogon => "Sign-in (Winlogon)",
        AutorunSource.ImageFileExecutionOptions => "Program debugger",
        AutorunSource.AppInitDlls => "AppInit DLLs",
        AutorunSource.BrowserPolicy => "Browser policy",
        AutorunSource.ScheduledTask => "Scheduled task",
        _ => "Service",
    };
}

/// <summary>Security (spec 23): a read-only audit of how Windows protection is set up, plus what starts by itself. Not an antivirus.</summary>
public sealed partial class SecurityViewModel : ObservableObject
{
    public static SecurityViewModel Shared { get; } = new();
    AppServices S => AppServices.Current;

    SecurityViewModel()
    {
        S.EnvironmentChanged += () => Ui.Post(() => { Checks.Clear(); _all = []; Autoruns.Clear(); State = ScreenState.NotScanned; });
    }

    [ObservableProperty] ScreenState _state = ScreenState.NotScanned;
    [ObservableProperty] string _statusText = "";
    [ObservableProperty] string _summary = "";
    [ObservableProperty] bool _showAll;
    public bool ShowConcerns => !ShowAll;
    public bool IsNotScanned => State == ScreenState.NotScanned;
    public bool IsScanning => State == ScreenState.Scanning;
    public bool IsResults => State == ScreenState.Results;
    public string Disclaimer => SecurityEvaluator.Disclaimer;
    public ObservableCollection<CheckRow> Checks { get; } = [];
    public ObservableCollection<AutorunRow> Autoruns { get; } = [];
    IReadOnlyList<AutorunEntry> _all = [];
    public string ConcernsTab => $"To look at ({_all.Count(a => a.Concern != null)})";
    public string AllTab => $"All ({_all.Count})";
    public bool NoConcerns => IsResults && !ShowAll && _all.All(a => a.Concern == null);

    partial void OnStateChanged(ScreenState value) { OnPropertyChanged(nameof(IsNotScanned)); OnPropertyChanged(nameof(IsScanning)); OnPropertyChanged(nameof(IsResults)); OnPropertyChanged(nameof(NoConcerns)); }
    partial void OnShowAllChanged(bool value) { OnPropertyChanged(nameof(ShowConcerns)); RefreshAutoruns(); }

    internal static (SecurityFacts Facts, IReadOnlyList<AutorunEntry> Autoruns) Collect(AppServices s)
    {
        if (s.IsDemo) return (SecurityDemo.Facts, PersistenceAudit.Evaluate(SecurityDemo.Autoruns(s.Env), s.Env));
        var facts = new WindowsSecurityFacts().Collect();
        var autoruns = new WindowsAutorunSource(new WinTrustSignatureChecker()).Read();
        return (facts, PersistenceAudit.Evaluate(autoruns, s.Env));
    }

    [RelayCommand]
    public async Task ScanAsync()
    {
        var previous = State;
        State = ScreenState.Scanning;
        try
        {
            var (facts, autoruns) = await Task.Run(() => Collect(S));
            Apply(SecurityEvaluator.Evaluate(facts), autoruns);
        }
        catch (Exception ex)
        {
            State = previous == ScreenState.Results ? previous : ScreenState.NotScanned;
            S.Toasts.Error("Security check failed: " + ex.Message);
        }
    }

    internal void Apply(IReadOnlyList<SecurityCheck> checks, IReadOnlyList<AutorunEntry> autoruns)
    {
        Checks.ReplaceWith(checks.OrderBy(c => c.Status switch { CheckStatus.Off => 0, CheckStatus.Unknown => 1, _ => 2 }).Select(c => new CheckRow(c)));
        _all = autoruns;
        var off = checks.Count(c => c.Status == CheckStatus.Off);
        var concerns = autoruns.Count(a => a.Concern != null);
        Summary = (off == 0 ? $"All {checks.Count(c => c.Status == CheckStatus.On)} checks that could be read are on." : $"{Fmt.Count(off, "protection")} off.") +
                  (concerns > 0 ? $" {Fmt.Count(concerns, "startup entry", "startup entries")} worth a look." : " Nothing unusual starts by itself.");
        StatusText = $"Checked {Fmt.Ago(DateTimeOffset.Now)}" + (S.IsDemo ? " · demo data" : "");
        // Pick the tab on the first check only; a rescan keeps the tab the user chose.
        if (!_tabChosen) ShowAll = concerns == 0;
        _tabChosen = true;
        RefreshAutoruns();
        State = ScreenState.Results;
        OnPropertyChanged(nameof(ConcernsTab));
        OnPropertyChanged(nameof(AllTab));
        S.Badges.Set("security", off + concerns > 0 ? $"{off + concerns}" : null);
    }

    void RefreshAutoruns()
    {
        Autoruns.ReplaceWith((ShowAll ? _all : _all.Where(a => a.Concern != null)).Select(a => new AutorunRow(a)));
        OnPropertyChanged(nameof(NoConcerns));
    }

    bool _tabChosen;
    [RelayCommand] void ShowTab(string? tab) => ShowAll = tab == "all";

    [RelayCommand]
    void Fix(CheckRow? row)
    {
        if (row?.Check.FixUri is { } uri && (uri.StartsWith("ms-settings:", StringComparison.Ordinal) || uri.StartsWith("windowsdefender:", StringComparison.Ordinal) || uri == "useraccountcontrolsettings"))
            ShellActions.OpenSettings(uri);
    }

    [RelayCommand] void Reveal(AutorunRow? row) { if (row?.Entry.Program is { } p) ShellActions.Reveal(p); }

    [RelayCommand]
    void CopyDetails(AutorunRow? row)
    {
        if (row == null) return;
        var e = row.Entry;
        ShellActions.CopyText(string.Join(Environment.NewLine, new[]
        {
            $"Name: {e.Name}", $"Where: {AutorunRow.SourceLabel(e.Source)} · {e.Location}", e.Command != null ? $"Command: {e.Command}" : null,
            e.Program != null ? $"Program: {e.Program}" : null, row.Signature.Length > 0 ? $"Signature: {row.Signature}" : null, e.Concern != null ? $"Why: {e.Concern}" : null,
        }.Where(l => l != null)));
        S.Toasts.Show("Details copied.");
    }

    [RelayCommand]
    async Task CheckOnlineAsync(AutorunRow? row)
    {
        if (row?.Entry.Program is not { } program) return;
        var ok = await S.Dialogs.ConfirmAsync(new ConfirmRequest
        {
            Title = "Look this file up on VirusTotal?",
            Message = $"CleanAnalog computes the file's SHA-256 fingerprint and opens VirusTotal's page for it in your browser. Only the fingerprint is sent, never the file.",
            Notes = [program],
            ConfirmText = "Open VirusTotal",
        });
        if (!ok) return;
        string? hash = null;
        try
        {
            hash = await Task.Run(() =>
            {
                using var f = new FileStream(program, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                return Convert.ToHexString(SHA256.HashData(f)).ToLowerInvariant();
            });
        }
        catch (Exception ex) { S.Toasts.Error("Could not read the file: " + ex.Message); return; }
        ShellActions.Open("https://www.virustotal.com/gui/file/" + hash);
        S.Toasts.Show("Only the file's SHA-256 was sent.", "Copy SHA-256", () => ShellActions.CopyText(hash));
    }

    [RelayCommand] void OpenStartupItems() => S.Navigation.Go("startup");
    [RelayCommand] void OpenWindowsSecurity() => ShellActions.OpenSettings("windowsdefender:");
}

/// <summary>Security as a Smart Scan area (read-only).</summary>
public sealed class SecuritySmartScan : ISmartScanSource
{
    public string ModuleId => "security";
    public int Order => 90;

    public Task<SmartScanFinding?> ScanAsync(IProgress<ScanProgress>? progress, CancellationToken ct) => Task.Run(() =>
    {
        progress?.Report(new ScanProgress(null, 0, 0, null, "Security"));
        var s = AppServices.Current;
        var (facts, autoruns) = SecurityViewModel.Collect(s);
        var checks = SecurityEvaluator.Evaluate(facts);
        Ui.Post(() => SecurityViewModel.Shared.Apply(checks, autoruns));
        var off = checks.Where(c => c.Status == CheckStatus.Off).Select(c => c.Title).ToList();
        var concerns = autoruns.Count(a => a.Concern != null);
        var summary = (off.Count == 0 ? "Protection is on." : $"Off: {string.Join(", ", off)}.") +
                      (concerns > 0 ? $" {Fmt.Count(concerns, "startup entry", "startup entries")} worth a look." : "");
        return (SmartScanFinding?)new SmartScanFinding(ModuleId, "Security", summary, 0, off.Count + concerns, [], off.Count + concerns > 0);
    }, ct);
}

/// <summary>Fake facts and autoruns for the demo.</summary>
public static class SecurityDemo
{
    public static readonly SecurityFacts Facts = new()
    {
        DefenderServiceEnabled = true, DefenderAntivirusEnabled = true, DefenderRealTime = true, DefenderSignatureAgeDays = 1, DefenderTamperProtection = true,
        Firewall = new Dictionary<string, bool?> { ["Domain"] = true, ["Private"] = true, ["Public"] = true },
        UacEnableLua = 1, UacConsentPromptBehaviorAdmin = 5, UacPromptOnSecureDesktop = 1,
        BitLockerProtection = 0, BitLockerShellState = "2",
        SmartScreenExplorer = "Warn",
        LastUpdateInstalled = DateTimeOffset.Now.AddDays(-62),
        SecureBoot = 1, MemoryIntegrity = 1,
    };

    public static IReadOnlyList<AutorunEntry> Autoruns(PathEnvironment env)
    {
        var signedMs = new SignatureInfo(true, true, "Microsoft Corporation");
        return
        [
            new AutorunEntry { Source = AutorunSource.RunKey, Name = "SecurityHealth", Location = @"HKLM\Software\Microsoft\Windows\CurrentVersion\Run",
                Command = @"%windir%\system32\SecurityHealthSystray.exe", Program = @"C:\Windows\System32\SecurityHealthSystray.exe", ProgramExists = true, Signature = signedMs },
            new AutorunEntry { Source = AutorunSource.RunKey, Name = "OneDrive", Location = @"HKCU\Software\Microsoft\Windows\CurrentVersion\Run",
                Command = "\"C:\\Program Files\\Microsoft OneDrive\\OneDrive.exe\" /background", Program = @"C:\Program Files\Microsoft OneDrive\OneDrive.exe", ProgramExists = true, Signature = signedMs },
            new AutorunEntry { Source = AutorunSource.RunKey, Name = "Discord", Location = @"HKCU\Software\Microsoft\Windows\CurrentVersion\Run",
                Command = Path.Combine(env.LocalAppData, "Discord", "Update.exe") + " --processStart Discord.exe", Program = Path.Combine(env.LocalAppData, "Discord", "Update.exe"),
                ProgramExists = true, Signature = new SignatureInfo(true, true, "Discord Inc.") },
            new AutorunEntry { Source = AutorunSource.RunKey, Name = "SysHelper", Location = @"HKCU\Software\Microsoft\Windows\CurrentVersion\Run",
                Command = Path.Combine(env.Temp, "sys_helper.exe") + " -silent", Program = Path.Combine(env.Temp, "sys_helper.exe"), ProgramExists = true, Signature = new SignatureInfo(false, false, null) },
            new AutorunEntry { Source = AutorunSource.RunKey, Name = "Updater", Location = @"HKCU\Software\Microsoft\Windows\CurrentVersion\Run",
                Command = "powershell.exe -w hidden -enc SQBFAFgAIAAoAE4AZQB3AC0ATwBiAGoA", Program = @"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe", ProgramExists = true, Signature = signedMs },
            new AutorunEntry { Source = AutorunSource.StartupFolder, Name = "Old Sync Tool.lnk", Location = Path.Combine(env.RoamingAppData, @"Microsoft\Windows\Start Menu\Programs\Startup"),
                Command = @"C:\Program Files\OldSync\sync.exe", Program = @"C:\Program Files\OldSync\sync.exe", ProgramExists = false },
            new AutorunEntry { Source = AutorunSource.StartupFolder, Name = "Spotify.lnk", Location = Path.Combine(env.RoamingAppData, @"Microsoft\Windows\Start Menu\Programs\Startup"),
                Command = Path.Combine(env.RoamingAppData, "Spotify", "Spotify.exe") + " --autostart", Program = Path.Combine(env.RoamingAppData, "Spotify", "Spotify.exe"),
                ProgramExists = true, Signature = new SignatureInfo(true, true, "Spotify AB") },
            new AutorunEntry { Source = AutorunSource.Winlogon, Name = "Shell", Location = @"HKLM\Software\Microsoft\Windows NT\CurrentVersion\Winlogon", Command = "explorer.exe" },
            new AutorunEntry { Source = AutorunSource.BrowserPolicy, Name = "Company Web Filter (Edge)", Location = @"HKLM\Software\Policies\Microsoft\Edge\ExtensionInstallForcelist",
                Command = "kpbhkmbjphlhkhdlbnhfnlfcmepkgdbo;https://edge.microsoft.com/extensionwebstorebase/v1/crx" },
        ];
    }
}
