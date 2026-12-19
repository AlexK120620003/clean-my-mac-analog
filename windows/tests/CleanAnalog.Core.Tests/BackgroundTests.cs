using CleanAnalog.Core.Background;
using CleanAnalog.Core.Services;
using CleanAnalog.Core.Settings;

namespace CleanAnalog.Core.Tests;

public class CleanupScheduleTests
{
    // 2026-12-19 is a Saturday.
    static readonly DateTime Sat0930 = new(2026, 12, 19, 9, 30, 0);

    static ScheduleSettings Weekly(DayOfWeek day, int hour) => new() { Enabled = true, Frequency = ScheduleFrequency.Weekly, Day = day, Hour = hour };
    static ScheduleSettings Daily(int hour) => new() { Enabled = true, Frequency = ScheduleFrequency.Daily, Hour = hour };

    [Fact]
    public void DailyNextRun()
    {
        Assert.Equal(new DateTime(2026, 12, 19, 10, 0, 0), CleanupSchedule.NextRun(Daily(10), Sat0930));
        Assert.Equal(new DateTime(2026, 12, 20, 9, 0, 0), CleanupSchedule.NextRun(Daily(9), Sat0930));
        // Strictly after: exactly at the hour gives tomorrow.
        Assert.Equal(new DateTime(2026, 12, 20, 10, 0, 0), CleanupSchedule.NextRun(Daily(10), new DateTime(2026, 12, 19, 10, 0, 0)));
    }

    [Fact]
    public void WeeklyNextRun()
    {
        Assert.Equal(new DateTime(2026, 12, 20, 10, 0, 0), CleanupSchedule.NextRun(Weekly(DayOfWeek.Sunday, 10), Sat0930));
        Assert.Equal(new DateTime(2026, 12, 19, 18, 0, 0), CleanupSchedule.NextRun(Weekly(DayOfWeek.Saturday, 18), Sat0930));
        Assert.Equal(new DateTime(2026, 12, 26, 8, 0, 0), CleanupSchedule.NextRun(Weekly(DayOfWeek.Saturday, 8), Sat0930));
        Assert.Equal(new DateTime(2026, 12, 21, 0, 0, 0), CleanupSchedule.NextRun(Weekly(DayOfWeek.Monday, 0), Sat0930));
        // Year boundary.
        Assert.Equal(new DateTime(2027, 1, 1, 23, 0, 0), CleanupSchedule.NextRun(Weekly(DayOfWeek.Friday, 23), new DateTime(2026, 12, 28, 12, 0, 0)));
    }

    [Fact]
    public void TurningOnNeverCleansRightAway()
    {
        var s = Weekly(DayOfWeek.Saturday, 9);
        // Enabled at 09:30 Saturday, after this week's 09:00 slot: not due until next Saturday.
        Assert.False(CleanupSchedule.IsDue(s, null, Sat0930, Sat0930));
        Assert.False(CleanupSchedule.IsDue(s, null, Sat0930, Sat0930.AddDays(6)));
        Assert.True(CleanupSchedule.IsDue(s, null, Sat0930, new DateTime(2026, 12, 26, 9, 0, 0)));
    }

    [Fact]
    public void MissedRunHappensLaterOnce()
    {
        var s = Daily(10);
        var enabled = new DateTime(2026, 12, 1, 8, 0, 0);
        var lastRun = new DateTime(2026, 12, 18, 10, 5, 0);
        // The PC was off at 10:00 on the 19th; the hourly check at 15:00 runs it.
        Assert.True(CleanupSchedule.IsDue(s, lastRun, enabled, new DateTime(2026, 12, 19, 15, 0, 0)));
        // After that run, nothing is due until tomorrow 10:00.
        var ranAt = new DateTime(2026, 12, 19, 15, 0, 5);
        Assert.False(CleanupSchedule.IsDue(s, ranAt, enabled, new DateTime(2026, 12, 19, 16, 0, 0)));
        Assert.True(CleanupSchedule.IsDue(s, ranAt, enabled, new DateTime(2026, 12, 20, 10, 0, 0)));
    }

    [Fact]
    public void OffIsNeverDue()
    {
        var s = Daily(10);
        s.Enabled = false;
        Assert.False(CleanupSchedule.IsDue(s, null, Sat0930.AddDays(-30), Sat0930));
        Assert.Null(CleanupSchedule.NextRunText(s, Sat0930));
    }

    [Fact]
    public void Texts()
    {
        Assert.Equal("Every Sunday at 10:00", CleanupSchedule.Describe(Weekly(DayOfWeek.Sunday, 10)));
        Assert.Equal("Every day at 07:00", CleanupSchedule.Describe(Daily(7)));
        Assert.Equal("Next cleanup today, 10:00", CleanupSchedule.NextRunText(Daily(10), Sat0930));
        Assert.Equal("Next cleanup tomorrow, 10:00", CleanupSchedule.NextRunText(Weekly(DayOfWeek.Sunday, 10), Sat0930));
        Assert.Equal("Next cleanup Wednesday, 10:00", CleanupSchedule.NextRunText(Weekly(DayOfWeek.Wednesday, 10), Sat0930));

        Assert.Equal("Nothing safe to clean this time.", ScheduledCleanupSummary.Text(0, 0, false, 0).Body);
        var dry = ScheduledCleanupSummary.Text(3_100_000_000, 42, true, 0);
        Assert.Equal("Scheduled cleanup (dry run)", dry.Title);
        Assert.StartsWith("42 items would be removed, about 3.1 GB. Nothing changed.", dry.Body);
        Assert.Equal("Removed 42 items, about 3.1 GB. 2 could not be removed.", ScheduledCleanupSummary.Text(3_100_000_000, 42, false, 2).Body);
    }
}

public class BackgroundCommandTests
{
    const string Exe = @"C:\Program Files\CleanAnalog\CleanAnalog.exe";

    sealed class FakeRunner : ICommandRunner
    {
        public bool TaskExists;
        public List<(string File, IReadOnlyList<string> Args)> Calls { get; } = [];
        public Task<CommandResult> RunAsync(string fileName, IReadOnlyList<string> args, TimeSpan? timeout = null, CancellationToken ct = default)
        {
            Calls.Add((fileName, args));
            var verb = args[0];
            if (verb == "/Query") return Task.FromResult(new CommandResult(TaskExists ? 0 : 1, "", TaskExists ? "" : "ERROR: The system cannot find the file specified."));
            if (verb == "/Create") TaskExists = true;
            if (verb == "/Delete") TaskExists = false;
            return Task.FromResult(new CommandResult(0, "SUCCESS", ""));
        }
    }

    sealed class FakeRunKey : IRunEntryStore
    {
        public Dictionary<string, string> Values { get; } = [];
        public int Writes;
        public string? Read(string name) => Values.TryGetValue(name, out var v) ? v : null;
        public void Write(string name, string value) { Writes++; Values[name] = value; }
        public void Remove(string name) => Values.Remove(name);
    }

    [Fact]
    public void TaskCommandLines()
    {
        Assert.Equal(["/Create", "/TN", "CleanAnalog Scheduled Cleanup", "/TR", $"\"{Exe}\" --scheduled-cleanup", "/SC", "HOURLY", "/MO", "1", "/RL", "LIMITED", "/F"],
            BackgroundCommands.CreateTaskArgs(Exe));
        Assert.Equal(["/Delete", "/TN", "CleanAnalog Scheduled Cleanup", "/F"], BackgroundCommands.DeleteTaskArgs());
        Assert.Equal(["/Query", "/TN", "CleanAnalog Scheduled Cleanup"], BackgroundCommands.QueryTaskArgs());
        Assert.Equal($"\"{Exe}\" --background", BackgroundCommands.RunEntryValue(Exe));
        Assert.Equal(@"C:\Windows\System32\schtasks.exe", BackgroundCommands.SchtasksPath(@"C:\Windows\System32"));
    }

    [Theory]
    [InlineData("CleanAnalog.exe")]
    [InlineData(@"C:\x\Clean\"" & calc.exe")]
    [InlineData(@"C:\x\CleanAnalog.dll")]
    [InlineData("")]
    public void RejectsOddProgramPaths(string path)
    {
        Assert.Throws<ArgumentException>(() => BackgroundCommands.CreateTaskArgs(path));
        Assert.Throws<ArgumentException>(() => BackgroundCommands.RunEntryValue(path));
    }

    [Fact]
    public async Task NothingIsRegisteredWhileSettingsAreOff()
    {
        var runner = new FakeRunner();
        var run = new FakeRunKey();
        var svc = new SchedulerService(runner, run, Exe, @"C:\Windows\System32\schtasks.exe");
        var r = await svc.ApplyAsync(scheduleEnabled: false, launchAtLogin: false);
        Assert.Empty(r.Actions);
        Assert.All(runner.Calls, c => Assert.Equal("/Query", c.Args[0]));   // read-only
        Assert.Empty(run.Values);
    }

    [Fact]
    public async Task TurningOnAndOffRegistersAndRemoves()
    {
        var runner = new FakeRunner();
        var run = new FakeRunKey();
        var svc = new SchedulerService(runner, run, Exe, @"C:\Windows\System32\schtasks.exe");

        var on = await svc.ApplyAsync(true, true);
        Assert.True(on.Ok);
        Assert.Equal(2, on.Actions.Count);
        var create = runner.Calls.Single(c => c.Args[0] == "/Create");
        Assert.Equal(@"C:\Windows\System32\schtasks.exe", create.File);
        Assert.Contains("--scheduled-cleanup", create.Args[4]);
        Assert.Equal($"\"{Exe}\" --background", run.Values["CleanAnalog"]);

        // Applying the same settings again changes nothing.
        runner.Calls.Clear();
        var again = await svc.ApplyAsync(true, true);
        Assert.Empty(again.Actions);
        Assert.DoesNotContain(runner.Calls, c => c.Args[0] == "/Create");
        Assert.Equal(1, run.Writes);

        var off = await svc.ApplyAsync(false, false);
        Assert.Equal(2, off.Actions.Count);
        Assert.Contains(runner.Calls, c => c.Args[0] == "/Delete");
        Assert.False(runner.TaskExists);
        Assert.Empty(run.Values);
    }

    [Fact]
    public async Task StaleRunEntryIsRewritten()
    {
        var run = new FakeRunKey();
        run.Values["CleanAnalog"] = "\"D:\\old\\CleanAnalog.exe\" --background";
        var svc = new SchedulerService(new FakeRunner(), run, Exe);
        var r = await svc.ApplyAsync(false, true);
        Assert.Single(r.Actions);
        Assert.Equal($"\"{Exe}\" --background", run.Values["CleanAnalog"]);
    }

    [Fact]
    public async Task RecordingServiceChangesNothingButLogs()
    {
        var svc = new RecordingSchedulerService(Exe);
        await svc.ApplyAsync(true, false);
        Assert.True((await svc.StatusAsync()).ScheduledTaskExists);
        Assert.Single(svc.Log);
        Assert.StartsWith("schtasks /Create", svc.Log[0]);
    }
}
