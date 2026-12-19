namespace CleanAnalog.Core.Settings;

/// <summary>Copies defaults over the live settings object (the shell holds a reference to it).</summary>
public static class SettingsReset
{
    public static void Apply(AppSettings target, AppSettings defaults)
    {
        target.Appearance = defaults.Appearance;
        target.Navigation = defaults.Navigation;
        target.TrayStyle = defaults.TrayStyle;
        target.DiskHistoryStyle = defaults.DiskHistoryStyle;
        target.AppIcon = defaults.AppIcon;
        target.ShowTrayIcon = defaults.ShowTrayIcon;
        target.LaunchAtLogin = defaults.LaunchAtLogin;
        target.DryRun = defaults.DryRun;
        target.DeleteRebuildablePermanently = defaults.DeleteRebuildablePermanently;
        target.SkipConfirmForSafe = defaults.SkipConfirmForSafe;
        target.LargeFileThresholdMB = defaults.LargeFileThresholdMB;
        target.Exclusions = defaults.Exclusions;
        target.Schedule = defaults.Schedule;
        target.Notifications = defaults.Notifications;
        // DemoData, OnboardingDone and ModuleState are kept: they are state, not preferences.
    }
}
