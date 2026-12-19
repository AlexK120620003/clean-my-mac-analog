using CleanAnalog.Core.Settings;

namespace CleanAnalog.Core.Tests;

public class SettingsTests
{
    [Fact]
    public void RoundTripsEverySettingThroughATempFile()
    {
        using var m = new TempMachine();
        var store = new SettingsStore(Path.Combine(m.Root, "settings.json"));
        var s = new AppSettings
        {
            Appearance = Appearance.Dark, Navigation = NavigationStyle.Dock, TrayStyle = TrayStyle.Tiles,
            DiskHistoryStyle = DiskHistoryStyle.Waterfall, AppIcon = AppIconStyle.Whirlpool,
            ShowTrayIcon = false, LaunchAtLogin = true, DryRun = false, DeleteRebuildablePermanently = true,
            SkipConfirmForSafe = true, LargeFileThresholdMB = 500, Exclusions = [@"D:\Keep", @"E:\Photos"],
            DemoData = true, OnboardingDone = true,
        };
        s.Schedule.Enabled = true; s.Schedule.Frequency = ScheduleFrequency.Daily; s.Schedule.Hour = 3;
        s.Notifications.CpuBusy = false;
        s.ModuleState["history.undone"] = "a,b";
        store.Save(s);
        Assert.Contains("\"dark\"", File.ReadAllText(store.FilePath), StringComparison.OrdinalIgnoreCase);

        var back = store.Load();
        Assert.Equal(Appearance.Dark, back.Appearance);
        Assert.Equal(NavigationStyle.Dock, back.Navigation);
        Assert.Equal(TrayStyle.Tiles, back.TrayStyle);
        Assert.Equal(DiskHistoryStyle.Waterfall, back.DiskHistoryStyle);
        Assert.Equal(AppIconStyle.Whirlpool, back.AppIcon);
        Assert.False(back.ShowTrayIcon);
        Assert.True(back.LaunchAtLogin);
        Assert.False(back.DryRun);
        Assert.True(back.DeleteRebuildablePermanently);
        Assert.True(back.SkipConfirmForSafe);
        Assert.Equal(500, back.LargeFileThresholdMB);
        Assert.Equal(new[] { @"D:\Keep", @"E:\Photos" }, back.Exclusions);
        Assert.True(back.Schedule.Enabled);
        Assert.Equal(ScheduleFrequency.Daily, back.Schedule.Frequency);
        Assert.Equal(3, back.Schedule.Hour);
        Assert.False(back.Notifications.CpuBusy);
        Assert.Equal("a,b", back.ModuleState["history.undone"]);
    }

    [Fact]
    public void MissingOrBrokenFileGivesSafeDefaults()
    {
        using var m = new TempMachine();
        var path = Path.Combine(m.Root, "settings.json");
        Assert.True(new SettingsStore(path).Load().DryRun);
        File.WriteAllText(path, "{ not json");
        var s = new SettingsStore(path).Load();
        Assert.True(s.DryRun);
        Assert.Equal(50, s.LargeFileThresholdMB);
    }

    [Fact]
    public void ResetKeepsStateButRestoresPreferences()
    {
        var s = new AppSettings { DryRun = false, Appearance = Appearance.Light, DemoData = true, OnboardingDone = true, Exclusions = [@"D:\x"] };
        s.ModuleState["k"] = "v";
        s.Schedule.Enabled = true;
        SettingsReset.Apply(s, new AppSettings());
        Assert.True(s.DryRun);
        Assert.Equal(Appearance.System, s.Appearance);
        Assert.Empty(s.Exclusions);
        Assert.False(s.Schedule.Enabled);
        Assert.True(s.DemoData);
        Assert.True(s.OnboardingDone);
        Assert.Equal("v", s.ModuleState["k"]);
    }

    [Fact]
    public void NextScheduledRun()
    {
        var wed = new DateTime(2026, 6, 17, 9, 0, 0); // Wednesday 09:00
        Assert.Null(SchedulePlanner.NextRun(new ScheduleSettings { Enabled = false }, wed));
        Assert.Equal(new DateTime(2026, 6, 17, 10, 0, 0), SchedulePlanner.NextRun(new ScheduleSettings { Enabled = true, Frequency = ScheduleFrequency.Daily, Hour = 10 }, wed));
        Assert.Equal(new DateTime(2026, 6, 18, 8, 0, 0), SchedulePlanner.NextRun(new ScheduleSettings { Enabled = true, Frequency = ScheduleFrequency.Daily, Hour = 8 }, wed));
        Assert.Equal(new DateTime(2026, 6, 21, 10, 0, 0), SchedulePlanner.NextRun(new ScheduleSettings { Enabled = true, Day = DayOfWeek.Sunday, Hour = 10 }, wed));
        Assert.Equal(new DateTime(2026, 6, 24, 9, 0, 0), SchedulePlanner.NextRun(new ScheduleSettings { Enabled = true, Day = DayOfWeek.Wednesday, Hour = 9 }, wed));
    }
}
