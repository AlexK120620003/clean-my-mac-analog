using System.Text.Json;
using System.Text.Json.Serialization;

namespace CleanAnalog.Core.Settings;

public enum Appearance { System, Light, Dark }
public enum NavigationStyle { Sidebar, Tabs, Dock }
public enum TrayStyle { Classic, Tide, Tiles, Compact }
public enum DiskHistoryStyle { TideLine, Chronicle, Waterfall }
public enum AppIconStyle { Broom, Disk, Pc, Whirlpool }
public enum ScheduleFrequency { Daily, Weekly }

public sealed class ScheduleSettings
{
    public bool Enabled { get; set; }
    public ScheduleFrequency Frequency { get; set; } = ScheduleFrequency.Weekly;
    public DayOfWeek Day { get; set; } = DayOfWeek.Sunday;
    public int Hour { get; set; } = 10;
    public DateTimeOffset? LastRun { get; set; }
}

public sealed class NotificationSettings
{
    public bool LowDisk { get; set; } = true;
    public bool MemoryPressure { get; set; } = true;
    public bool CpuBusy { get; set; } = false;
    public bool NewStartupItems { get; set; } = true;
    public bool JunkBuildup { get; set; } = true;
}

/// <summary>All user preferences. Stored in %APPDATA%\CleanAnalog\settings.json.</summary>
public sealed class AppSettings
{
    // General
    public Appearance Appearance { get; set; } = Appearance.System;
    /// <summary>UI language; System picks Russian on a Russian Windows, otherwise English.</summary>
    public CleanAnalog.Core.Localization.AppLanguage Language { get; set; } = CleanAnalog.Core.Localization.AppLanguage.System;
    public NavigationStyle Navigation { get; set; } = NavigationStyle.Sidebar;
    public TrayStyle TrayStyle { get; set; } = TrayStyle.Classic;
    public DiskHistoryStyle DiskHistoryStyle { get; set; } = DiskHistoryStyle.TideLine;
    public AppIconStyle AppIcon { get; set; } = AppIconStyle.Broom;
    public bool ShowTrayIcon { get; set; } = true;
    public bool LaunchAtLogin { get; set; }

    // Cleanup
    /// <summary>On by default: cleanups only report what they would do.</summary>
    public bool DryRun { get; set; } = true;
    public bool DeleteRebuildablePermanently { get; set; }
    public bool SkipConfirmForSafe { get; set; }
    public int LargeFileThresholdMB { get; set; } = 50;

    public List<string> Exclusions { get; set; } = [];
    public ScheduleSettings Schedule { get; set; } = new();
    public NotificationSettings Notifications { get; set; } = new();

    // Advanced
    public bool DemoData { get; set; }
    public bool OnboardingDone { get; set; }

    /// <summary>Free-form per-module state (last visit, last check, etc.).</summary>
    public Dictionary<string, string> ModuleState { get; set; } = [];

    public AppSettings Clone() => JsonSerializer.Deserialize<AppSettings>(JsonSerializer.Serialize(this, SettingsStore.Options), SettingsStore.Options)!;

    /// <summary>
    /// Copies every setting from <paramref name="other"/> into this object (deep: nothing is shared).
    /// Used to apply a reload in place, since the app and its modules hold on to this instance.
    /// </summary>
    public void CopyFrom(AppSettings other)
    {
        var copy = other.Clone();
        foreach (var p in typeof(AppSettings).GetProperties(System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.Instance))
            if (p.CanRead && p.CanWrite) p.SetValue(this, p.GetValue(copy));
    }
}

/// <summary>
/// Reads and writes settings.json. Writes are atomic (temp file + move). More than one CleanAnalog
/// process can use the file (the window, a --scheduled-cleanup run), so a save never blindly overwrites
/// what another process wrote meanwhile: it merges per setting (see <see cref="SettingsMerge"/>), and
/// <see cref="Reload"/> picks up changes another process made.
/// </summary>
public sealed class SettingsStore
{
    internal static readonly JsonSerializerOptions Options = new()
    {
        WriteIndented = true,
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        Converters = { new JsonStringEnumConverter() },
    };

    readonly object _gate = new();

    public SettingsStore(string filePath) { FilePath = filePath; }

    public string FilePath { get; }

    /// <summary>The file as this process last read or wrote it (null before the first successful read or write).</summary>
    public string? LastJson { get; private set; }

    public static string DefaultPath(string roamingAppData) => Path.Combine(roamingAppData, "CleanAnalog", "settings.json");

    public static string Serialize(AppSettings settings) => JsonSerializer.Serialize(settings, Options);

    public static AppSettings? TryParse(string json)
    {
        try { return JsonSerializer.Deserialize<AppSettings>(json, Options); }
        catch { return null; }
    }

    public AppSettings Load()
    {
        lock (_gate)
        {
            var text = ReadFile();
            if (text != null && TryParse(text) is { } s)
            {
                LastJson = text;
                return s;
            }
            // Missing or broken file: start from defaults rather than crash.
            return new AppSettings();
        }
    }

    /// <summary>
    /// Writes the settings. When another process changed the file since this one last read or wrote it,
    /// its changes are merged in: settings this process changed win, the rest keep the other process's
    /// values, and <paramref name="settings"/> is updated in place. Returns true when that brought in changes.
    /// </summary>
    public bool Save(AppSettings settings)
    {
        lock (_gate)
        {
            var mine = Serialize(settings);
            var result = mine;
            var disk = ReadFile();
            if (disk != null && LastJson != null && disk != LastJson && TryParse(disk) != null)
                result = SettingsMerge.Merge(LastJson, mine, disk);
            Directory.CreateDirectory(Path.GetDirectoryName(FilePath)!);
            var tmp = FilePath + ".tmp";
            File.WriteAllText(tmp, result);
            File.Move(tmp, FilePath, overwrite: true);
            LastJson = result;
            if (result == mine) return false;
            settings.CopyFrom(TryParse(result)!);
            return true;
        }
    }

    /// <summary>
    /// Reads the file again and applies what another process changed to <paramref name="settings"/> (in place,
    /// so everyone holding the object sees it). A missing, unreadable or broken file changes nothing.
    /// Returns true when a setting changed.
    /// </summary>
    public bool Reload(AppSettings settings)
    {
        lock (_gate)
        {
            var disk = ReadFile();
            if (disk == null || disk == LastJson || TryParse(disk) == null) return false;
            var mine = Serialize(settings);
            var result = LastJson == null ? disk : SettingsMerge.Merge(LastJson, mine, disk);
            LastJson = disk;
            if (result == mine) return false;
            settings.CopyFrom(TryParse(result)!);
            return true;
        }
    }

    string? ReadFile()
    {
        for (int attempt = 0; ; attempt++)
        {
            try { return File.Exists(FilePath) ? File.ReadAllText(FilePath) : null; }
            catch (IOException) when (attempt < 3) { Thread.Sleep(30); } // another process is replacing it
            catch { return null; }
        }
    }
}
