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
}

public sealed class SettingsStore
{
    internal static readonly JsonSerializerOptions Options = new()
    {
        WriteIndented = true,
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        Converters = { new JsonStringEnumConverter() },
    };

    public SettingsStore(string filePath) { FilePath = filePath; }

    public string FilePath { get; }

    public static string DefaultPath(string roamingAppData) => Path.Combine(roamingAppData, "CleanAnalog", "settings.json");

    public AppSettings Load()
    {
        try
        {
            if (File.Exists(FilePath))
                return JsonSerializer.Deserialize<AppSettings>(File.ReadAllText(FilePath), Options) ?? new AppSettings();
        }
        catch { /* broken file: start from defaults rather than crash */ }
        return new AppSettings();
    }

    public void Save(AppSettings settings)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(FilePath)!);
        var tmp = FilePath + ".tmp";
        File.WriteAllText(tmp, JsonSerializer.Serialize(settings, Options));
        File.Move(tmp, FilePath, overwrite: true);
    }
}
