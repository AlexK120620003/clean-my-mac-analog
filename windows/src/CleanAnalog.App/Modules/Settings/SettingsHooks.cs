namespace CleanAnalog.App.Modules.Settings;

/// <summary>
/// Hooks the Settings screen raises for parts it does not own. Settings only stores values
/// (AppSettings + SaveSettings); the background group applies schedule and launch at sign-in,
/// the shell shows onboarding. Subscribe from an IStartupHook.
/// </summary>
public static class SettingsHooks
{
    /// <summary>Launch at sign-in was switched (the new value is already saved).</summary>
    public static event Action<bool>? LaunchAtLoginChanged;
    /// <summary>The scheduled cleanup was switched or its time changed (already saved).</summary>
    public static event Action? ScheduleChanged;
    /// <summary>"Show onboarding again" was pressed (OnboardingDone is already false).</summary>
    public static event Action? ShowOnboardingRequested;
    /// <summary>The tray icon was switched on or off (already saved).</summary>
    public static event Action<bool>? TrayIconChanged;

    internal static bool HasOnboardingHandler => ShowOnboardingRequested != null;

    internal static void RaiseLaunchAtLogin(bool on) => LaunchAtLoginChanged?.Invoke(on);
    internal static void RaiseSchedule() => ScheduleChanged?.Invoke();
    internal static void RaiseShowOnboarding() => ShowOnboardingRequested?.Invoke();
    internal static void RaiseTrayIcon(bool on) => TrayIconChanged?.Invoke(on);
}
