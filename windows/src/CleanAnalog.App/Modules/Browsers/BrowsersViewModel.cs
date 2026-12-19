using System.Collections.ObjectModel;
using System.Diagnostics;
using System.IO;
using CleanAnalog.App.Modules.AiClutter;
using CleanAnalog.App.Modules.Common;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Browsers;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Journal;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Paths;
using CleanAnalog.Platform.Browsers;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace CleanAnalog.App.Modules.Browsers;

public sealed class ProcessRow(BrowserProcess p)
{
    public BrowserProcess Process { get; } = p;
    public int Pid => Process.Process.Pid;
    /// <summary>English kind (journal titles).</summary>
    public string KindEnglish => Process.KindLabel;
    public string Kind => L.T(Process.KindLabel);
    public string Explanation => L.T(Process.KindExplanation);
    public long Memory => Process.Process.MemoryBytes;
    public string Cpu => Process.Process.CpuTime.TotalSeconds < 60 ? L.F("{0:0} s CPU", Process.Process.CpuTime.TotalSeconds) : L.F("{0:0} min CPU", Process.Process.CpuTime.TotalMinutes);
}

public sealed partial class BrowserRow : ObservableObject
{
    public BrowserRow(BrowserProcessGroup g)
    {
        Group = g;
        Processes = g.Processes.Select(p => new ProcessRow(p)).ToList();
    }
    public BrowserProcessGroup Group { get; }
    public IReadOnlyList<ProcessRow> Processes { get; }
    public string Name => Group.Browser.Name;
    public string Summary => L.F("{0} · {1} memory · {2} for pages and extensions", Fmt.Count(Group.Processes.Count, "process", "processes"), Fmt.Bytes(Group.MemoryBytes), Group.Processes.Count(p => p.Kind == BrowserProcessKind.Pages));
    public string QuitLabel => L.F("Quit {0}", Name);
    [ObservableProperty] [NotifyPropertyChangedFor(nameof(ToggleLabel))] bool _expanded;
    public string ToggleLabel => Expanded ? L.T("Hide processes") : L.T("Show processes");
}

public sealed class ExtensionRow(BrowserExtension e)
{
    public BrowserExtension Ext { get; } = e;
    public string Name => Ext.Name;
    public string Browser => Ext.BrowserName;
    public string Meta => string.Join(" · ", new[] { Ext.Version is { } v ? L.F("Version {0}", v) : null, Ext.Profiles.Count > 0 ? L.F("Profiles: {0}", string.Join(", ", Ext.Profiles)) : null, Ext.Enabled ? null : L.T("Turned off") }.Where(s => s != null));
    public string? Description => Ext.Description;
    public bool AllSites => Ext.AllSites;
    public bool Forced => Ext.ForcedByPolicy;
    public string Id => Ext.Id;
    public double Opacity => Ext.Enabled ? 1 : 0.6;
}

/// <summary>Browsers (spec 20): processes and their memory, installed extensions. Tabs need a browser extension on Windows.</summary>
public sealed partial class BrowsersViewModel : ObservableObject
{
    public static BrowsersViewModel Shared { get; } = new();
    AppServices S => AppServices.Current;

    BrowsersViewModel()
    {
        S.EnvironmentChanged += () => Ui.Post(() => { Browsers.Clear(); Extensions.Clear(); State = ScreenState.NotScanned; });
    }

    [ObservableProperty] ScreenState _state = ScreenState.NotScanned;
    [ObservableProperty] string _statusText = "";
    [ObservableProperty] bool _showExtensions;
    [ObservableProperty] string _filter = "";
    public bool IsNotScanned => State == ScreenState.NotScanned;
    public bool IsScanning => State == ScreenState.Scanning;
    public bool IsResults => State == ScreenState.Results;
    public bool ShowProcesses => !ShowExtensions;
    partial void OnStateChanged(ScreenState value) { OnPropertyChanged(nameof(IsNotScanned)); OnPropertyChanged(nameof(IsScanning)); OnPropertyChanged(nameof(IsResults)); }
    partial void OnShowExtensionsChanged(bool value) => OnPropertyChanged(nameof(ShowProcesses));
    partial void OnFilterChanged(string value) => RefreshExtensions();

    public ObservableCollection<BrowserRow> Browsers { get; } = [];
    public ObservableCollection<ExtensionRow> Extensions { get; } = [];
    IReadOnlyList<BrowserExtension> _allExtensions = [];
    public bool NoBrowsersRunning => IsResults && Browsers.Count == 0;
    public string ExtensionsSummary => _allExtensions.Count == 0 ? L.T("No extensions found.") :
        _allExtensions.Any(e => e.ForcedByPolicy)
            ? L.F("{0}, {1} with access to all websites, {2} installed by a policy.", Fmt.Count(_allExtensions.Count, "extension"), _allExtensions.Count(e => e.AllSites), _allExtensions.Count(e => e.ForcedByPolicy))
            : L.F("{0}, {1} with access to all websites.", Fmt.Count(_allExtensions.Count, "extension"), _allExtensions.Count(e => e.AllSites));

    internal (IProcessSnapshotSource Snap, IProcessTerminator Term, IExtensionPolicyReader Policy) Services() =>
        S.IsDemo ? (BrowsersDemo.Snapshot, BrowsersDemo.Terminator, BrowsersDemo.Policies)
                 : (new WmiProcessSnapshot(), new WindowsProcessTerminator(), new RegistryExtensionPolicies());

    [RelayCommand]
    public Task ScanAsync() => ReadAsync(quiet: false);

    /// <summary>
    /// Reads processes and extensions. <paramref name="quiet"/> (after End or Quit) keeps the list on screen
    /// instead of the Scanning state. Either way, open process lists stay open.
    /// </summary>
    async Task ReadAsync(bool quiet)
    {
        var previous = State;
        if (!quiet || previous != ScreenState.Results) State = ScreenState.Scanning;
        BrowsersDemo.Ensure(S.Env);
        var (snap, _, policy) = Services();
        try
        {
            var expanded = Browsers.Where(b => b.Expanded).Select(b => b.Name).ToHashSet(StringComparer.OrdinalIgnoreCase);
            var (groups, exts) = await Task.Run(() => (BrowserProcesses.Group(snap.Snapshot()), new ExtensionScanner(S.Env, policy).Scan()));
            Browsers.ReplaceWith(groups.Select(g => new BrowserRow(g) { Expanded = expanded.Contains(g.Browser.Name) }));
            _allExtensions = exts;
            RefreshExtensions();
            StatusText = L.F("Checked {0}", Fmt.Ago(DateTimeOffset.Now)) + (S.IsDemo ? " · " + L.T("demo data") : "");
            State = ScreenState.Results;
            OnPropertyChanged(nameof(NoBrowsersRunning));
            OnPropertyChanged(nameof(ExtensionsSummary));
        }
        catch (Exception ex)
        {
            State = previous == ScreenState.Results ? previous : ScreenState.NotScanned;
            S.Toasts.Error(L.F("Could not read browsers: {0}", ex.Message));
        }
    }

    void RefreshExtensions()
    {
        IEnumerable<BrowserExtension> list = _allExtensions;
        if (!string.IsNullOrWhiteSpace(Filter))
            list = list.Where(e => e.Name.Contains(Filter, StringComparison.OrdinalIgnoreCase) || e.BrowserName.Contains(Filter, StringComparison.OrdinalIgnoreCase) || e.Id.Contains(Filter, StringComparison.OrdinalIgnoreCase));
        Extensions.ReplaceWith(list.OrderByDescending(e => e.ForcedByPolicy).ThenByDescending(e => e.AllSites).ThenBy(e => e.Name, StringComparer.OrdinalIgnoreCase).Select(e => new ExtensionRow(e)));
    }

    [RelayCommand] void ShowTab(string? tab) => ShowExtensions = tab == "extensions";
    [RelayCommand] void Toggle(BrowserRow? row) { if (row != null) row.Expanded = !row.Expanded; }
    [RelayCommand] void OpenPrivacy() => S.Navigation.Go("privacy");

    [RelayCommand]
    async Task QuitBrowserAsync(BrowserRow? row)
    {
        if (row == null) return;
        var dry = S.Settings.DryRun;
        var ok = await S.Dialogs.ConfirmAsync(new ConfirmRequest
        {
            Title = dry ? L.F("Simulate quitting {0}?", row.Name) : L.F("Quit {0}?", row.Name),
            Message = L.F("{0} is asked to close its windows, like clicking X. It may offer to restore your tabs next time.", row.Name),
            Notes = dry ? [L.T("Dry run is on, so nothing will change. You get the same report.")] : [],
            ConfirmText = dry ? L.T("Run dry run") : L.F("Quit {0}", row.Name),
        });
        if (!ok) return;
        var pids = row.Group.MainPids.ToList();
        int asked = 0;
        if (!dry) asked = await Task.Run(() => Services().Term.CloseWindows(row.Group.Processes.Select(p => p.Process.Pid)));
        S.Journal.Append(new OperationRecord { Module = "browsers", Mode = "action", DryRun = dry, Succeeded = dry ? 1 : asked, Title = $"Browsers · Quit {row.Name}" });
        if (dry) { S.Toasts.Show(L.F("Dry run: {0} would be asked to quit. Nothing changed.", row.Name), L.T("Turn off dry run"), () => S.Navigation.Go("settings")); return; }
        S.Toasts.Show(asked > 0 ? L.F("Asked {0} to quit.", row.Name) : L.F("{0} has no open window to close. Quit it from its menu.", row.Name), isError: asked == 0);
        await Task.Delay(1500);
        await ReadAsync(quiet: true);
    }

    [RelayCommand]
    async Task EndProcessAsync(ProcessRow? row)
    {
        if (row == null) return;
        var dry = S.Settings.DryRun;
        var ok = await S.Dialogs.ConfirmAsync(new ConfirmRequest
        {
            Title = dry ? L.T("Simulate ending this process?") : L.F("End this {0} process?", L.IsRussian ? row.Kind : row.KindEnglish.ToLowerInvariant()),
            Message = row.Explanation,
            Notes = dry ? [L.T("Dry run is on, so nothing will change. You get the same report.")] : [],
            ConfirmText = dry ? L.T("Run dry run") : L.T("End process"),
            Destructive = !dry,
        });
        if (!ok) return;
        string? error = null;
        if (!dry) error = await Task.Run(() => Services().Term.Kill(row.Pid));
        S.Journal.Append(new OperationRecord
        {
            Module = "browsers", Mode = "action", DryRun = dry, Succeeded = error == null ? 1 : 0, Failed = error == null ? 0 : 1,
            Title = $"Browsers · End process {row.Pid} ({row.KindEnglish})", Errors = error == null ? [] : [new OperationError(row.Pid.ToString(), error)],
        });
        if (dry) { S.Toasts.Show(L.F("Dry run: process {0} would be ended. Nothing changed.", row.Pid), L.T("Turn off dry run"), () => S.Navigation.Go("settings")); return; }
        S.Toasts.Show(error == null ? L.F("Ended process {0}.", row.Pid) : L.F("Could not end process {0}: {1}", row.Pid, error), isError: error != null);
        await ReadAsync(quiet: true);
    }

    [RelayCommand]
    void OpenExtensionsPage(ExtensionRow? row)
    {
        if (row?.Ext.ExtensionsPage is not { } page) return;
        var b = BrowserCatalog.ById(row.Ext.BrowserId);
        if (b == null || S.IsDemo) { S.Toasts.Show(L.F("Open {0} in {1} to remove or turn off {2}.", page, row.Browser, row.Name)); return; }
        try { Process.Start(new ProcessStartInfo(b.Process, page) { UseShellExecute = true }); }
        catch { S.Toasts.Show(L.F("Open {0} in {1} to remove or turn off {2}.", page, row.Browser, row.Name)); }
    }

    [RelayCommand] void RevealExtension(ExtensionRow? row) { if (row?.Ext.Path is { } p) ShellActions.Reveal(p); }
    [RelayCommand] void CopyExtensionId(ExtensionRow? row) { if (row != null) ShellActions.CopyText(row.Id); }
}

/// <summary>Demo processes (nothing real is touched) and extension files on the demo machine.</summary>
public static class BrowsersDemo
{
    sealed class FakeSnap : IProcessSnapshotSource
    {
        public IReadOnlyList<ProcessSnapshot> Snapshot()
        {
            const long MB = 1_000_000;
            var chrome = @"C:\Program Files\Google\Chrome\Application\chrome.exe";
            var edge = @"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe";
            var list = new List<ProcessSnapshot>
            {
                new(4100, "chrome.exe", chrome, $"\"{chrome}\"", 310 * MB, TimeSpan.FromMinutes(14)),
                new(4120, "chrome.exe", chrome, $"\"{chrome}\" --type=gpu-process", 420 * MB, TimeSpan.FromMinutes(9)),
                new(4130, "chrome.exe", chrome, $"\"{chrome}\" --type=utility --utility-sub-type=network.mojom.NetworkService", 48 * MB, TimeSpan.FromMinutes(2)),
                new(4131, "chrome.exe", chrome, $"\"{chrome}\" --type=utility --utility-sub-type=storage.mojom.StorageService", 22 * MB, TimeSpan.FromSeconds(30)),
                new(4132, "chrome.exe", chrome, $"\"{chrome}\" --type=utility --utility-sub-type=audio.mojom.AudioService", 15 * MB, TimeSpan.FromSeconds(12)),
                new(4140, "chrome.exe", chrome, $"\"{chrome}\" --type=crashpad-handler", 8 * MB, TimeSpan.FromSeconds(1)),
                new(5100, "msedge.exe", edge, $"\"{edge}\"", 180 * MB, TimeSpan.FromMinutes(3)),
                new(5110, "msedge.exe", edge, $"\"{edge}\" --type=gpu-process", 140 * MB, TimeSpan.FromMinutes(1)),
                new(5120, "msedge.exe", edge, $"\"{edge}\" --type=renderer", 95 * MB, TimeSpan.FromSeconds(40)),
            };
            for (int i = 0; i < 14; i++)
                list.Add(new(4200 + i, "chrome.exe", chrome, $"\"{chrome}\" --type=renderer --renderer-client-id={i + 5}", (40 + i * 23) * MB, TimeSpan.FromSeconds(20 + i * 17)));
            return list;
        }
    }

    sealed class FakeTerm : IProcessTerminator
    {
        public string? Kill(int pid) => null;
        public int CloseWindows(IEnumerable<int> pids) => 1;
    }

    sealed class FakePolicies : IExtensionPolicyReader
    {
        public IReadOnlySet<string> ForcedIds(BrowserInfo browser) =>
            browser.Id == "edge" ? new HashSet<string> { "kpbhkmbjphlhkhdlbnhfnlfcmepkgdbo" } : new HashSet<string>();
    }

    public static readonly IProcessSnapshotSource Snapshot = new FakeSnap();
    public static readonly IProcessTerminator Terminator = new FakeTerm();
    public static readonly IExtensionPolicyReader Policies = new FakePolicies();

    public static void Ensure(PathEnvironment env) => DemoOnce.Ensure(env, "browsers-1", e =>
    {
        var states = new Dictionary<string, Dictionary<string, bool>>();
        void Chromium(string userData, string profile, string id, string version, string manifest, bool enabled = true)
        {
            var dir = Path.Combine(userData, profile, "Extensions", id, version);
            Directory.CreateDirectory(dir);
            File.WriteAllText(Path.Combine(dir, "manifest.json"), manifest);
            var prefs = Path.Combine(userData, profile, "Preferences");
            if (!states.TryGetValue(prefs, out var d)) states[prefs] = d = [];
            d[id] = enabled;
        }
        var chrome = Path.Combine(e.LocalAppData, "Google", "Chrome", "User Data");
        var edge = Path.Combine(e.LocalAppData, "Microsoft", "Edge", "User Data");
        Chromium(chrome, "Default", "cjpalhdlnbpafiamejdnhcphjbkeiagm", "1.60.0_0",
            """{"name":"uBlock Origin","version":"1.60.0","description":"Finally, an efficient blocker.","permissions":["storage","webRequest"],"host_permissions":["<all_urls>"]}""");
        Chromium(chrome, "Default", "nngceckbapebfimnlniiiahkandclblb", "2024.11.1_0",
            """{"name":"__MSG_appName__","default_locale":"en","version":"2024.11.1","content_scripts":[{"matches":["http://*/*","https://*/*"],"js":["c.js"]}]}""");
        var loc = Path.Combine(chrome, "Default", "Extensions", "nngceckbapebfimnlniiiahkandclblb", "2024.11.1_0", "_locales", "en");
        Directory.CreateDirectory(loc);
        File.WriteAllText(Path.Combine(loc, "messages.json"), """{"appName":{"message":"Bitwarden Password Manager"}}""");
        Chromium(chrome, "Default", "aapocclcgogkmnckokdopfmhonfmgoek", "0.10_0", """{"name":"Slides","version":"0.10","permissions":["storage"]}""");
        Chromium(chrome, "Profile 1", "cjpalhdlnbpafiamejdnhcphjbkeiagm", "1.60.0_0",
            """{"name":"uBlock Origin","version":"1.60.0","permissions":["storage"],"host_permissions":["<all_urls>"]}""");
        Chromium(chrome, "Profile 1", "gighmmpiobklfepjocnamgkkbiglidom", "6.9.0_0",
            """{"name":"Coupon Finder Pro","version":"6.9.0","permissions":["tabs","cookies","<all_urls>"]}""", enabled: false);
        Chromium(edge, "Default", "kpbhkmbjphlhkhdlbnhfnlfcmepkgdbo", "4.2_0",
            """{"name":"Company Web Filter","version":"4.2","permissions":["webRequest","*://*/*"]}""");
        Chromium(edge, "Default", "odfafepnkmbhccpbejgmiehpchacaeak", "1.61.0_0",
            """{"name":"uBlock Origin","version":"1.61.0","host_permissions":["<all_urls>"]}""");
        foreach (var (prefs, d) in states)
        {
            var settings = string.Join(",", d.Select(kv => $"\"{kv.Key}\":{{\"state\":{(kv.Value ? 1 : 0)}}}"));
            File.WriteAllText(prefs, "{\"extensions\":{\"settings\":{" + settings + "}}}");
        }
        var ff = Path.Combine(e.RoamingAppData, "Mozilla", "Firefox", "Profiles", "x1y2.default-release");
        Directory.CreateDirectory(ff);
        File.WriteAllText(Path.Combine(ff, "extensions.json"), """
        {"addons":[
          {"id":"uBlock0@raymondhill.net","type":"extension","location":"app-profile","version":"1.60.0","active":true,"defaultLocale":{"name":"uBlock Origin"},"userPermissions":{"origins":["<all_urls>"]}},
          {"id":"addon@darkreader.org","type":"extension","location":"app-profile","version":"4.9.96","active":true,"defaultLocale":{"name":"Dark Reader"},"userPermissions":{"origins":["*://*/*"]}},
          {"id":"formautofill@mozilla.org","type":"extension","location":"app-builtin","version":"1.0","active":true,"defaultLocale":{"name":"Form Autofill"}}
        ]}
        """);
    });
}
