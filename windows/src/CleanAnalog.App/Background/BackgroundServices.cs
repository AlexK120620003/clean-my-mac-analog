using System.Diagnostics;
using System.Windows;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Background;
using CleanAnalog.Core.Settings;
using CleanAnalog.Platform.Background;

namespace CleanAnalog.App.Background;

/// <summary>
/// Scheduled cleanup task and launch at sign-in (spec 28). Applies the settings group E's Settings
/// screen stores: nothing is registered until the user turns a setting on. A --demo session only
/// records what it would do (<see cref="RecordingSchedulerService"/>), so development never registers anything.
/// </summary>
public static class BackgroundServices
{
    const string EnabledAtKey = "schedule.enabledAt";
    static ISchedulerService? _scheduler;
    static (bool Schedule, bool Login)? _applied;

    static AppServices S => AppServices.Current;

    public static string ExePath => Environment.ProcessPath ?? System.IO.Path.Combine(AppContext.BaseDirectory, "CleanAnalog.exe");

    public static ISchedulerService Scheduler => _scheduler ??= S.SessionOnly
        ? new RecordingSchedulerService(ExePath)
        : new SchedulerService(S.Commands, new RegistryRunEntryStore(), ExePath);

    /// <summary>When the schedule was turned on (so turning it on never cleans at once).</summary>
    public static DateTime ScheduleEnabledAt
    {
        get => DateTime.TryParse(S.GetState(EnabledAtKey), System.Globalization.CultureInfo.InvariantCulture,
            System.Globalization.DateTimeStyles.RoundtripKind, out var d) ? d : DateTime.Now;
        private set => S.SetState(EnabledAtKey, value.ToString("O", System.Globalization.CultureInfo.InvariantCulture));
    }

    /// <summary>"Next cleanup Sunday, 10:00" or null when the schedule is off.</summary>
    public static string? NextRunText => CleanupSchedule.NextRunText(S.Settings.Schedule, DateTime.Now);

    /// <summary>Makes Task Scheduler and the Run key match the settings. Runs nothing when both are off and were never applied on.</summary>
    public static async Task ApplyAsync(bool startup = false)
    {
        var s = S.Settings;
        var want = (s.Schedule.Enabled, s.LaunchAtLogin);
        if (_applied == want) return;
        var previous = _applied;
        _applied = want;
        if (s.Schedule.Enabled && (previous is not { Schedule: true }) && (!startup || S.GetState(EnabledAtKey) == null))
            ScheduleEnabledAt = DateTime.Now;
        // At startup with everything off there is nothing to check or undo.
        if (startup && !want.Enabled && !want.LaunchAtLogin) return;
        try
        {
            var r = await Scheduler.ApplyAsync(want.Enabled, want.LaunchAtLogin);
            foreach (var a in r.Actions) Debug.WriteLine("[background] " + a);
            if (!r.Ok) S.Toasts.Error(string.Join(" ", r.Errors));
        }
        catch (Exception ex) { S.Toasts.Error(Core.Localization.L.F("Could not update background tasks: {0}", ex.Message)); }
    }
}

/// <summary>Starts the health sampler and applies background settings at startup and whenever they change.</summary>
public sealed class BackgroundStartupHook : IStartupHook
{
    public int Order => 10;

    public void OnStartup(StartupEventArgs e)
    {
        if (e.Args.Contains("--scheduled-cleanup")) return;
        HealthMonitor.Shared.Start();
        Notifier.Initialize();
        App.Exiting += HealthMonitor.Shared.Stop;
        AppServices.Current.SettingsChanged += () => _ = BackgroundServices.ApplyAsync();
        Application.Current.Dispatcher.BeginInvoke(() => _ = BackgroundServices.ApplyAsync(startup: true));
    }
}

/// <summary>--scheduled-cleanup [--force]: the hourly Task Scheduler run (spec 28.1).</summary>
public sealed class ScheduledCleanupHook : IStartupHook
{
    public int Order => 5;

    public void OnStartup(StartupEventArgs e)
    {
        if (!e.Args.Contains("--scheduled-cleanup")) return;
        var force = e.Args.Contains("--force");
        Application.Current.Dispatcher.BeginInvoke(async () =>
        {
            try { await ScheduledCleanup.RunAsync(force); }
            catch (Exception ex) { Debug.WriteLine(ex); }
            finally
            {
                // Stay alive only if a window was opened meanwhile (a click on the notification).
                if (Application.Current.Windows.Count == 0) Application.Current.Shutdown();
            }
        });
    }
}
