using CleanAnalog.Core.Removal;
using CleanAnalog.Core.Safety;
using CleanAnalog.Core.Settings;

namespace CleanAnalog.Core.Tests;

/// <summary>Settings apply at once and two CleanAnalog processes never undo each other's changes.</summary>
public class SettingsLiveTests
{
    static (SettingsStore A, SettingsStore B, AppSettings SA, AppSettings SB) TwoProcesses(TempMachine m, Action<AppSettings>? seed = null)
    {
        var path = Path.Combine(m.Root, "CleanAnalog", "settings.json");
        var first = new AppSettings();
        seed?.Invoke(first);
        new SettingsStore(path).Save(first);
        var a = new SettingsStore(path);
        var b = new SettingsStore(path);
        return (a, b, a.Load(), b.Load());
    }

    [Fact]
    public void ASaveKeepsWhatAnotherProcessChangedMeanwhile()
    {
        using var m = new TempMachine();
        var (a, b, sa, sb) = TwoProcesses(m);

        sa.DryRun = false;                     // the window turns dry run off
        Assert.False(a.Save(sa));
        sb.Schedule.LastRun = DateTimeOffset.Now; // a scheduled run, started earlier, records its run
        Assert.True(b.Save(sb));               // ...and must not turn dry run back on

        var disk = new SettingsStore(a.FilePath).Load();
        Assert.False(disk.DryRun);
        Assert.NotNull(disk.Schedule.LastRun);
        Assert.False(sb.DryRun);               // the saving process sees the merged value too
    }

    [Fact]
    public void WhenBothChangeTheSameSettingTheLaterSaveWins()
    {
        using var m = new TempMachine();
        var (a, b, sa, sb) = TwoProcesses(m);
        sa.Appearance = Appearance.Dark; a.Save(sa);
        sb.Appearance = Appearance.Light; b.Save(sb);
        Assert.Equal(Appearance.Light, new SettingsStore(a.FilePath).Load().Appearance);
    }

    [Fact]
    public void ModuleStateMergesPerKeyIncludingRemovals()
    {
        using var m = new TempMachine();
        var (a, b, sa, sb) = TwoProcesses(m, s => { s.ModuleState["old"] = "1"; s.ModuleState["keep"] = "k"; });
        sa.ModuleState["fromA"] = "a"; sa.ModuleState.Remove("old"); a.Save(sa);
        sb.ModuleState["fromB"] = "b"; b.Save(sb);

        var disk = new SettingsStore(a.FilePath).Load().ModuleState;
        Assert.Equal("a", disk["fromA"]);
        Assert.Equal("b", disk["fromB"]);
        Assert.Equal("k", disk["keep"]);
        Assert.False(disk.ContainsKey("old"));
    }

    [Fact]
    public void ReloadAppliesAnotherProcessChangesInPlace()
    {
        using var m = new TempMachine();
        var (a, b, sa, sb) = TwoProcesses(m);
        var notifications = sa.Notifications;

        sb.DryRun = false; sb.Exclusions = [@"D:\Keep"]; sb.Notifications.CpuBusy = true; sb.LargeFileThresholdMB = 500;
        b.Save(sb);

        Assert.True(a.Reload(sa));
        Assert.False(sa.DryRun);
        Assert.Equal([@"D:\Keep"], sa.Exclusions);
        Assert.True(sa.Notifications.CpuBusy);
        Assert.Equal(500, sa.LargeFileThresholdMB);
        Assert.False(ReferenceEquals(sb.Exclusions, sa.Exclusions)); // deep copy, nothing shared
        Assert.NotNull(notifications);

        Assert.False(a.Reload(sa)); // nothing new
    }

    [Fact]
    public void ReloadIgnoresOwnWritesAndBrokenFiles()
    {
        using var m = new TempMachine();
        var (a, _, sa, _) = TwoProcesses(m);
        sa.TrayStyle = TrayStyle.Tide;
        a.Save(sa);
        Assert.False(a.Reload(sa));

        File.WriteAllText(a.FilePath, "{ \"dryRun\": fal");   // half-written by someone else
        Assert.False(a.Reload(sa));
        Assert.Equal(TrayStyle.Tide, sa.TrayStyle);

        File.Delete(a.FilePath);
        Assert.False(a.Reload(sa));
        Assert.Equal(TrayStyle.Tide, sa.TrayStyle);
    }

    [Fact]
    public void ReloadKeepsLocalChangesNotSavedYet()
    {
        using var m = new TempMachine();
        var (a, b, sa, sb) = TwoProcesses(m);
        sa.Navigation = NavigationStyle.Dock;          // changed here, not saved
        sb.DryRun = false; b.Save(sb);                 // saved elsewhere
        Assert.True(a.Reload(sa));
        Assert.Equal(NavigationStyle.Dock, sa.Navigation);
        Assert.False(sa.DryRun);
    }

    [Fact]
    public void CopyFromCopiesEverySettingDeeply()
    {
        var source = new AppSettings { DryRun = false, AppIcon = AppIconStyle.Pc, Exclusions = [@"C:\X"], LargeFileThresholdMB = 1000 };
        source.Schedule.Enabled = true;
        source.ModuleState["k"] = "v";
        var target = new AppSettings();
        target.CopyFrom(source);
        Assert.Equal(SettingsStore.Serialize(source), SettingsStore.Serialize(target));
        source.Exclusions.Add(@"C:\Y");
        source.ModuleState["k"] = "changed";
        Assert.Single(target.Exclusions);
        Assert.Equal("v", target.ModuleState["k"]);
    }

    [Fact]
    public void ExclusionsApplyToThePolicyAndToResultsOnScreen()
    {
        using var m = new TempMachine();
        var file = m.File(Path.Combine(m.Env.Documents, "Keep", "movie.mkv"));
        var settings = new AppSettings();
        var scope = new RemovalScope { AllowsUserData = true };
        Assert.True(new SafetyPolicy(m.Env, settings.Exclusions).Check(file, scope).Allowed);

        var sigBefore = ExclusionList.Signature(settings.Exclusions);
        settings.Exclusions = [Path.Combine(m.Env.Documents, "Keep") + "\\"];
        Assert.NotEqual(sigBefore, ExclusionList.Signature(settings.Exclusions));

        // The policy is rebuilt from the live list, so the next check (and every removal) sees it.
        var d = new SafetyPolicy(m.Env, settings.Exclusions).Check(file, scope);
        Assert.False(d.Allowed);
        Assert.Equal("In your exclusions", d.Reason);
        Assert.True(ExclusionList.Contains(settings.Exclusions, file));
        Assert.True(ExclusionList.Contains(settings.Exclusions, Path.Combine(m.Env.Documents, "KEEP")));
        Assert.False(ExclusionList.Contains(settings.Exclusions, Path.Combine(m.Env.Documents, "Keeper", "a.txt")));
        Assert.Equal(ExclusionList.Signature([@"C:\A\", @"c:\b"]), ExclusionList.Signature([@"C:\B", @"c:\a"]));
    }

    [Fact]
    public void WatcherReportsAnotherProcessSaveOnceDebounced()
    {
        using var m = new TempMachine();
        var path = Path.Combine(m.Root, "CleanAnalog", "settings.json");
        new SettingsStore(path).Save(new AppSettings());
        int calls = 0;
        using var fired = new ManualResetEventSlim();
        using var watcher = new SettingsFileWatcher(path, () => { Interlocked.Increment(ref calls); fired.Set(); }, debounceMs: 150);
        Assert.True(watcher.IsWatching);

        var other = new SettingsStore(path);
        var s = other.Load();
        s.DryRun = false; other.Save(s);
        s.AppIcon = AppIconStyle.Disk; other.Save(s);

        Assert.True(fired.Wait(TimeSpan.FromSeconds(5)));
        Thread.Sleep(600);
        Assert.Equal(1, calls);
    }
}
