using System.Windows;
using CleanAnalog.App.Services;

namespace CleanAnalog.App.Modules.Settings;

/// <summary>
/// Settings that live outside AppSettings proper but must still follow every settings change at once,
/// including a reload of settings.json saved by another CleanAnalog process: Animations (module state
/// "motion.mode", read by <see cref="Theme.Motion"/>).
/// </summary>
public sealed class SettingsLiveHooks : IStartupHook
{
    public int Order => -5;

    public void OnStartup(StartupEventArgs e)
    {
        AppServices.Current.SettingsChanged += Theme.Motion.Refresh;
    }
}
