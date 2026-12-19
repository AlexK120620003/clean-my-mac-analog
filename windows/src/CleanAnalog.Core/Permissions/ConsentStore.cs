namespace CleanAnalog.Core.Permissions;

/// <summary>One raw key of HKCU\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore.</summary>
public sealed record ConsentKey(
    string Capability,
    /// <summary>Package family name, or for desktop apps the exe path with '#' for '\'. Null for the capability's own key.</summary>
    string? App,
    bool NonPackaged,
    string? Value,
    long? LastUsedStart,
    long? LastUsedStop,
    bool MachineWide = false);

/// <summary>Reads the consent store (registry). Read-only.</summary>
public interface IConsentStoreReader
{
    IReadOnlyList<ConsentKey> Read();
}

public enum ConsentDecision { Allowed, Denied, NotDecided }

public sealed record CapabilityInfo(string Id, string Title, string SettingsUri, bool Sensitive);

public sealed record AppPermission
{
    public required CapabilityInfo Capability { get; init; }
    public required string AppKey { get; init; }
    public required string AppName { get; init; }
    public bool Desktop { get; init; }
    /// <summary>Desktop app whose program file is gone (Windows still keeps its decision).</summary>
    public bool Missing { get; init; }
    public string? ExePath { get; init; }
    public ConsentDecision Decision { get; init; }
    public DateTimeOffset? LastUsed { get; init; }
    /// <summary>Using it right now (start time set, stop time 0).</summary>
    public bool InUse { get; init; }
}

public sealed record CapabilitySwitch(CapabilityInfo Capability, ConsentDecision Global, ConsentDecision? DesktopApps);

public sealed record PermissionSnapshot(IReadOnlyList<AppPermission> Entries, IReadOnlyList<CapabilitySwitch> Switches);

/// <summary>Turns consent store keys into readable permissions. Pure logic.</summary>
public static class ConsentStore
{
    public static readonly IReadOnlyList<CapabilityInfo> Capabilities =
    [
        new("webcam", "Camera", "ms-settings:privacy-webcam", true),
        new("microphone", "Microphone", "ms-settings:privacy-microphone", true),
        new("location", "Location", "ms-settings:privacy-location", true),
        new("graphicsCaptureProgrammatic", "Screenshots and screen recording", "ms-settings:privacy-graphicscaptureprogrammatic", true),
        new("graphicsCaptureWithoutBorder", "Screen capture without border", "ms-settings:privacy-graphicscapturewithoutborder", true),
        new("broadFileSystemAccess", "File system", "ms-settings:privacy-broadfilesystemaccess", true),
        new("contacts", "Contacts", "ms-settings:privacy-contacts", true),
        new("appointments", "Calendar", "ms-settings:privacy-calendar", false),
        new("email", "Email", "ms-settings:privacy-email", true),
        new("chat", "Messaging", "ms-settings:privacy-messaging", true),
        new("phoneCall", "Phone calls", "ms-settings:privacy-phonecalls", true),
        new("phoneCallHistory", "Call history", "ms-settings:privacy-callhistory", true),
        new("userAccountInformation", "Account info", "ms-settings:privacy-accountinfo", false),
        new("userNotificationListener", "Notifications", "ms-settings:privacy-notifications", true),
        new("userDataTasks", "Tasks", "ms-settings:privacy-tasks", false),
        new("radios", "Radios", "ms-settings:privacy-radios", false),
        new("bluetoothSync", "Other devices", "ms-settings:privacy-customdevices", false),
        new("appDiagnostics", "App diagnostics", "ms-settings:privacy-appdiagnostics", false),
        new("documentsLibrary", "Documents", "ms-settings:privacy-documents", false),
        new("picturesLibrary", "Pictures", "ms-settings:privacy-pictures", false),
        new("videosLibrary", "Videos", "ms-settings:privacy-documents", false),
        new("musicLibrary", "Music library", "ms-settings:privacy-musiclibrary", false),
        new("activity", "Motion and activity", "ms-settings:privacy-motion", false),
        new("cellularData", "Cellular data", "ms-settings:privacy-cellulardata", false),
        new("gazeInput", "Eye tracker", "ms-settings:privacy-eyetracker", false),
        new("humanInterfaceDevice", "Human interface devices", "ms-settings:privacy-customdevices", false),
        new("systemAIModels", "Text and image generation", "ms-settings:privacy-systemaimodels", false),
        new("passkeys", "Passkeys", "ms-settings:privacy", true),
        new("wifiData", "Wi-Fi data", "ms-settings:privacy", false),
    ];

    public static CapabilityInfo Info(string id) =>
        Capabilities.FirstOrDefault(c => string.Equals(c.Id, id, StringComparison.OrdinalIgnoreCase)) ?? new CapabilityInfo(id, id, "ms-settings:privacy", false);

    public static ConsentDecision Decision(string? value) => value?.Trim() switch
    {
        var v when string.Equals(v, "Allow", StringComparison.OrdinalIgnoreCase) => ConsentDecision.Allowed,
        var v when string.Equals(v, "Deny", StringComparison.OrdinalIgnoreCase) => ConsentDecision.Denied,
        _ => ConsentDecision.NotDecided,
    };

    /// <summary>"C:#Program Files#Zoom#bin#Zoom.exe" → "C:\Program Files\Zoom\bin\Zoom.exe".</summary>
    public static string ExePathFromKey(string key) => key.Replace('#', '\\');

    /// <summary>"Microsoft.WindowsCamera_8wekyb3d8bbwe" → "Windows Camera"; "Zoom.exe" path → "Zoom".</summary>
    public static string AppName(string key, bool desktop)
    {
        if (desktop)
        {
            var exe = Path.GetFileNameWithoutExtension(ExePathFromKey(key));
            return exe.Length > 0 ? exe : key;
        }
        var name = key.Split('_')[0];
        var parts = name.Split('.');
        var last = parts.Length > 1 ? string.Join('.', parts.Skip(1)) : name;
        if (parts.Length > 1 && parts[0] == "Microsoft" && last.StartsWith("Windows", StringComparison.Ordinal) && last.Length > 7)
            last = "Windows " + last[7..];
        return SplitCamel(last);
    }

    static string SplitCamel(string s)
    {
        if (s.Contains(' ') || s.Contains('.')) return s;
        var sb = new System.Text.StringBuilder();
        for (int i = 0; i < s.Length; i++)
        {
            if (i > 0 && char.IsUpper(s[i]) && char.IsLower(s[i - 1])) sb.Append(' ');
            sb.Append(s[i]);
        }
        return sb.ToString();
    }

    public static DateTimeOffset? FromFileTime(long? ft)
    {
        if (ft is not > 0) return null;
        try { return DateTimeOffset.FromFileTime(ft.Value); } catch { return null; }
    }

    public static PermissionSnapshot Build(IEnumerable<ConsentKey> keys, Func<string, bool>? fileExists = null)
    {
        fileExists ??= File.Exists;
        var entries = new List<AppPermission>();
        var globals = new Dictionary<string, ConsentDecision>(StringComparer.OrdinalIgnoreCase);
        var desktop = new Dictionary<string, ConsentDecision>(StringComparer.OrdinalIgnoreCase);
        foreach (var k in keys)
        {
            if (k.App == null)
            {
                if (k.NonPackaged) desktop[k.Capability] = Decision(k.Value);
                else if (!k.MachineWide) globals[k.Capability] = Decision(k.Value);
                continue;
            }
            var info = Info(k.Capability);
            var exe = k.NonPackaged ? ExePathFromKey(k.App) : null;
            entries.Add(new AppPermission
            {
                Capability = info,
                AppKey = k.App,
                AppName = AppName(k.App, k.NonPackaged),
                Desktop = k.NonPackaged,
                ExePath = exe,
                Missing = exe != null && Path.IsPathFullyQualified(exe) && !fileExists(exe),
                Decision = Decision(k.Value),
                LastUsed = FromFileTime(k.LastUsedStop is > 0 ? k.LastUsedStop : k.LastUsedStart),
                InUse = k.LastUsedStart is > 0 && k.LastUsedStop is 0,
            });
        }
        var switches = globals.Keys.Union(desktop.Keys, StringComparer.OrdinalIgnoreCase)
            .Select(c => new CapabilitySwitch(Info(c), globals.GetValueOrDefault(c, ConsentDecision.NotDecided), desktop.TryGetValue(c, out var d) ? d : null))
            .ToList();
        return new PermissionSnapshot(
            entries.OrderByDescending(e => e.Capability.Sensitive).ThenBy(e => e.AppName, StringComparer.OrdinalIgnoreCase).ToList(),
            switches);
    }

    public static string DecisionLabel(ConsentDecision d) => d switch
    {
        ConsentDecision.Allowed => "Allowed",
        ConsentDecision.Denied => "Denied",
        _ => "Not decided",
    };
}
