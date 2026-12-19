using System.Collections.ObjectModel;
using CleanAnalog.App.Modules.Common;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Permissions;
using CleanAnalog.Platform.Permissions;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace CleanAnalog.App.Modules.Permissions;

public sealed class PermissionLine
{
    public required string Title { get; init; }
    public string? Sub { get; init; }
    public required ConsentDecision Decision { get; init; }
    public string DecisionText => L.T(ConsentStore.DecisionLabel(Decision));
    public bool Allowed => Decision == ConsentDecision.Allowed;
    public DateTimeOffset? LastUsed { get; init; }
    public string LastUsedText => InUse ? L.T("In use now") : LastUsed is { } d ? L.F("Last used {0}", Fmt.Relative(d).ToLower(L.Culture)) : L.T("Not used yet");
    public bool InUse { get; init; }
    public bool Missing { get; init; }
    public required string SettingsUri { get; init; }
    public string? ExePath { get; init; }
}

public sealed class PermissionGroup
{
    public required string Title { get; init; }
    public string? Subtitle { get; init; }
    public string Glyph { get; init; } = "\uE72E";
    public string? SettingsUri { get; init; }
    public string? SettingsLabel { get; init; }
    public bool Sensitive { get; init; }
    /// <summary>Capability id when grouped by permission (for ordering; titles are translated).</summary>
    public string? CapabilityId { get; init; }
    public bool HasSettings => SettingsUri != null;
    public required IReadOnlyList<PermissionLine> Lines { get; init; }
    /// <summary>What a line is: an app (grouped by permission) or a permission (grouped by app).</summary>
    public string LineNoun { get; init; } = "app";
    public string CountText => L.F("{0} of {1} allowed", Lines.Count(l => l.Allowed), Fmt.Count(Lines.Count, LineNoun));
}

/// <summary>App Permissions (spec 22): which apps may use the camera, microphone, location and more. Read-only; changes happen in Settings.</summary>
public sealed partial class PermissionsViewModel : ObservableObject
{
    public static PermissionsViewModel Shared { get; } = new();
    AppServices S => AppServices.Current;

    PermissionsViewModel()
    {
        S.EnvironmentChanged += () => Ui.Post(() => { _snapshot = null; Groups.Clear(); State = ScreenState.NotScanned; });
    }

    PermissionSnapshot? _snapshot;
    [ObservableProperty] ScreenState _state = ScreenState.NotScanned;
    [ObservableProperty] string _statusText = "";
    [ObservableProperty] string _filter = "";
    [ObservableProperty] bool _byApp;
    [ObservableProperty] bool _onlyAllowed;
    [ObservableProperty] string _summary = "";
    public bool ByPermission => !ByApp;
    public bool IsNotScanned => State == ScreenState.NotScanned;
    public bool IsScanning => State == ScreenState.Scanning;
    public bool IsResults => State == ScreenState.Results;
    public bool NothingMatches => IsResults && Groups.Count == 0;
    public ObservableCollection<PermissionGroup> Groups { get; } = [];

    partial void OnStateChanged(ScreenState value) { OnPropertyChanged(nameof(IsNotScanned)); OnPropertyChanged(nameof(IsScanning)); OnPropertyChanged(nameof(IsResults)); }
    partial void OnFilterChanged(string value) => Refresh();
    partial void OnOnlyAllowedChanged(bool value) => Refresh();
    partial void OnByAppChanged(bool value) { OnPropertyChanged(nameof(ByPermission)); Refresh(); }

    internal IConsentStoreReader Reader => S.IsDemo ? PermissionsDemo.Reader : new RegistryConsentStore();

    [RelayCommand]
    public async Task ScanAsync()
    {
        State = ScreenState.Scanning;
        try
        {
            var reader = Reader;
            Func<string, bool>? exists = S.IsDemo ? p => !p.Contains("OldScreenRecorder", StringComparison.OrdinalIgnoreCase) : null;
            _snapshot = await Task.Run(() => ConsentStore.Build(reader.Read(), exists));
            var e = _snapshot.Entries;
            var sensitiveAllowed = e.Where(x => x.Capability.Sensitive && x.Decision == ConsentDecision.Allowed).Select(x => x.AppKey).Distinct().Count();
            var inUse = e.Where(x => x.InUse).Select(x => L.T(x.Capability.Title)).Distinct().ToList();
            Summary = L.F("{0} may use the camera, microphone, location or other sensitive data.", Fmt.Count(sensitiveAllowed, "app")) +
                      (inUse.Count > 0 ? " " + L.F("In use now: {0}.", string.Join(", ", inUse)) : "") +
                      (e.Any(x => x.Missing) ? " " + L.T("Some entries belong to apps that are no longer on this PC.") : "");
            StatusText = L.F("Read {0}", Fmt.Ago(DateTimeOffset.Now)) + (S.IsDemo ? " · " + L.T("demo data") : "");
            State = ScreenState.Results;
            Refresh();
        }
        catch (Exception ex)
        {
            State = _snapshot == null ? ScreenState.NotScanned : ScreenState.Results;
            S.Toasts.Error(L.F("Could not read app permissions: {0}", ex.Message));
        }
    }

    void Refresh()
    {
        if (_snapshot == null) return;
        IEnumerable<AppPermission> list = _snapshot.Entries;
        if (OnlyAllowed) list = list.Where(e => e.Decision == ConsentDecision.Allowed);
        if (!string.IsNullOrWhiteSpace(Filter))
            list = list.Where(e => e.AppName.Contains(Filter, StringComparison.OrdinalIgnoreCase) || e.Capability.Title.Contains(Filter, StringComparison.OrdinalIgnoreCase)
                                  || L.T(e.Capability.Title).Contains(Filter, StringComparison.OrdinalIgnoreCase));
        var entries = list.ToList();
        Groups.ReplaceWith(ByApp ? GroupByApp(entries) : GroupByPermission(entries));
        OnPropertyChanged(nameof(NothingMatches));
    }

    IEnumerable<PermissionGroup> GroupByPermission(List<AppPermission> entries)
    {
        var switches = _snapshot!.Switches.ToDictionary(s => s.Capability.Id, StringComparer.OrdinalIgnoreCase);
        return entries.GroupBy(e => e.Capability.Id, StringComparer.OrdinalIgnoreCase)
            .Select(g =>
            {
                var cap = g.First().Capability;
                string? sub = null;
                if (switches.TryGetValue(cap.Id, out var sw))
                    sub = sw.Global == ConsentDecision.Denied ? L.T("Turned off for all apps on this PC.")
                        : sw.DesktopApps == ConsentDecision.Denied ? L.T("On for Store apps; off for desktop apps.")
                        : L.T("On for this PC. Each app below has its own switch.");
                return new PermissionGroup
                {
                    Title = L.T(cap.Title), Subtitle = sub, SettingsUri = cap.SettingsUri, SettingsLabel = L.F("Open {0} in Settings", L.T(cap.Title)),
                    Glyph = Glyph(cap.Id), Sensitive = cap.Sensitive, CapabilityId = cap.Id,
                    Lines = g.OrderByDescending(e => e.InUse).ThenByDescending(e => e.Decision == ConsentDecision.Allowed).ThenByDescending(e => e.LastUsed).ThenBy(e => e.AppName)
                        .Select(e => new PermissionLine
                        {
                            Title = e.AppName, Sub = e.Desktop ? (e.Missing ? L.T("Desktop app, no longer on this PC") : L.T("Desktop app")) : L.T("Store app"),
                            Decision = e.Decision, LastUsed = e.LastUsed, InUse = e.InUse, Missing = e.Missing, SettingsUri = cap.SettingsUri, ExePath = e.ExePath,
                        }).ToList(),
                };
            })
            .OrderByDescending(g => g.Sensitive)
            .ThenBy(g => Order(g.CapabilityId));
    }

    static IEnumerable<PermissionGroup> GroupByApp(List<AppPermission> entries) =>
        entries.GroupBy(e => e.AppKey, StringComparer.OrdinalIgnoreCase)
            .Select(g =>
            {
                var f = g.First();
                return new PermissionGroup
                {
                    Title = f.AppName,
                    Subtitle = f.Desktop ? (f.Missing ? L.F("Desktop app, no longer on this PC: {0}", f.ExePath) : L.F("Desktop app: {0}", f.ExePath)) : L.T("Store app"),
                    Glyph = f.Desktop ? "\uE7C4" : "\uE719",
                    LineNoun = "permission",
                    Lines = g.OrderByDescending(e => e.InUse).ThenByDescending(e => e.Decision == ConsentDecision.Allowed).ThenBy(e => L.T(e.Capability.Title), StringComparer.CurrentCultureIgnoreCase)
                        .Select(e => new PermissionLine
                        {
                            Title = L.T(e.Capability.Title), Decision = e.Decision, LastUsed = e.LastUsed, InUse = e.InUse, Missing = e.Missing, SettingsUri = e.Capability.SettingsUri,
                        }).ToList(),
                };
            })
            .OrderByDescending(g => g.Lines.Any(l => l.InUse)).ThenByDescending(g => g.Lines.Count(l => l.Allowed)).ThenBy(g => g.Title, StringComparer.OrdinalIgnoreCase);

    static int Order(string? capabilityId)
    {
        var i = ConsentStore.Capabilities.ToList().FindIndex(c => string.Equals(c.Id, capabilityId, StringComparison.OrdinalIgnoreCase));
        return i < 0 ? 999 : i;
    }

    static string Glyph(string id) => id switch
    {
        "webcam" => "\uE714",
        "microphone" => "\uE720",
        "location" => "\uE81D",
        "graphicsCaptureProgrammatic" or "graphicsCaptureWithoutBorder" => "\uE7F4",
        "contacts" => "\uE77B",
        "appointments" => "\uE787",
        "email" => "\uE715",
        "userNotificationListener" => "\uEA8F",
        "broadFileSystemAccess" or "documentsLibrary" => "\uE8B7",
        "picturesLibrary" => "\uEB9F",
        _ => "\uE72E",
    };

    [RelayCommand] void ShowView(string? v) => ByApp = v == "app";
    [RelayCommand] void OpenSettings(string? uri) { if (!string.IsNullOrEmpty(uri) && uri.StartsWith("ms-settings:", StringComparison.Ordinal)) ShellActions.OpenSettings(uri); }
    [RelayCommand] void OpenPrivacySettings() => ShellActions.OpenSettings("ms-settings:privacy");
}

/// <summary>Fake consent store for the demo.</summary>
public static class PermissionsDemo
{
    sealed class FakeReader : IConsentStoreReader
    {
        public IReadOnlyList<ConsentKey> Read()
        {
            long Ago(double days) => DateTimeOffset.Now.AddDays(-days).ToFileTime();
            return
            [
                new("webcam", null, false, "Allow", null, null),
                new("webcam", null, true, "Allow", null, null),
                new("webcam", "Microsoft.WindowsCamera_8wekyb3d8bbwe", false, "Allow", Ago(12), Ago(12)),
                new("webcam", "C:#Users#demo#AppData#Local#Discord#app-1.0.9172#Discord.exe", true, "Allow", Ago(2), Ago(2)),
                new("webcam", "C:#Program Files#Zoom#bin#Zoom.exe", true, "Allow", Ago(0.02), 0),
                new("webcam", "MicrosoftTeams_8wekyb3d8bbwe", false, "Deny", null, null),
                new("microphone", null, false, "Allow", null, null),
                new("microphone", "C:#Program Files#Zoom#bin#Zoom.exe", true, "Allow", Ago(0.02), 0),
                new("microphone", "C:#Users#demo#AppData#Local#Discord#app-1.0.9172#Discord.exe", true, "Allow", Ago(2), Ago(2)),
                new("microphone", "C:#Program Files#OldScreenRecorder#recorder.exe", true, "Allow", Ago(400), Ago(400)),
                new("microphone", "Microsoft.WindowsSoundRecorder_8wekyb3d8bbwe", false, "Allow", Ago(60), Ago(60)),
                new("microphone", "SpotifyAB.SpotifyMusic_zpdnekdrzrea0", false, "Deny", null, null),
                new("location", null, false, "Allow", null, null),
                new("location", null, true, "Deny", null, null),
                new("location", "Microsoft.WindowsMaps_8wekyb3d8bbwe", false, "Allow", Ago(30), Ago(30)),
                new("location", "Microsoft.BingWeather_8wekyb3d8bbwe", false, "Allow", Ago(0.5), Ago(0.5)),
                new("location", "Microsoft.WindowsCamera_8wekyb3d8bbwe", false, "Deny", null, null),
                new("graphicsCaptureProgrammatic", "C:#Program Files#OBS Studio#bin#64bit#obs64.exe", true, "Allow", Ago(5), Ago(5)),
                new("contacts", "microsoft.windowscommunicationsapps_8wekyb3d8bbwe", false, "Allow", Ago(90), Ago(90)),
                new("userNotificationListener", "Microsoft.YourPhone_8wekyb3d8bbwe", false, "Allow", Ago(1), Ago(1)),
                new("appointments", "microsoft.windowscommunicationsapps_8wekyb3d8bbwe", false, "Allow", Ago(90), Ago(90)),
                new("broadFileSystemAccess", "Microsoft.WindowsTerminal_8wekyb3d8bbwe", false, "Prompt", null, null),
            ];
        }
    }

    public static readonly IConsentStoreReader Reader = new FakeReader();
}
