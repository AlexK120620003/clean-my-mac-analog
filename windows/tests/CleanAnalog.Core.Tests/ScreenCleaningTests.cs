using CleanAnalog.Core.Monitoring;
using CleanAnalog.Core.ScreenCleaning;

namespace CleanAnalog.Core.Tests;

public class ScreenCleaningSessionTests
{
    static readonly DateTimeOffset T0 = new(2026, 12, 19, 12, 0, 0, TimeSpan.Zero);
    const int Esc = ScreenCleaningSession.VkEscape;
    const int KeyA = 0x41;

    [Fact]
    public void TimerAlwaysEndsTheSession()
    {
        var s = new ScreenCleaningSession(T0, 60);
        Assert.Null(s.Tick(T0.AddSeconds(59.9)));
        Assert.Equal(ScreenCleaningEndReason.Timer, s.Tick(T0.AddSeconds(60)));
        Assert.Equal(0, s.Remaining(T0.AddSeconds(70)));
    }

    [Fact]
    public void DurationIsCappedAtFiveMinutes()
    {
        var s = new ScreenCleaningSession(T0, 3600);
        Assert.Equal(300, s.Duration);
        Assert.Equal(ScreenCleaningEndReason.Timer, s.Tick(T0.AddMinutes(5)));
    }

    [Fact]
    public void HoldingEscForTwoSecondsEnds()
    {
        var s = new ScreenCleaningSession(T0, 60);
        s.KeyDown(Esc, T0.AddSeconds(5));
        s.KeyDown(Esc, T0.AddSeconds(5.5));   // key repeat keeps the start time
        Assert.True(s.IsHoldingExitKey);
        Assert.Equal(0.5, s.ExitProgress(T0.AddSeconds(6)), 3);
        Assert.Null(s.Tick(T0.AddSeconds(6.9)));
        Assert.Equal(ScreenCleaningEndReason.ExitKeyHeld, s.Tick(T0.AddSeconds(7)));
        Assert.Equal(1, s.ExitProgress(T0.AddSeconds(8)));
    }

    [Fact]
    public void ReleasingEscEarlyResetsTheHoldAndOtherKeysDoNothing()
    {
        var s = new ScreenCleaningSession(T0, 60);
        s.KeyDown(Esc, T0.AddSeconds(1));
        s.KeyUp(Esc, T0.AddSeconds(2.5));
        s.KeyDown(KeyA, T0.AddSeconds(2.6));
        Assert.False(s.IsHoldingExitKey);
        Assert.Null(s.Tick(T0.AddSeconds(4)));
        s.KeyDown(Esc, T0.AddSeconds(10));
        Assert.Null(s.Tick(T0.AddSeconds(11.5)));
        Assert.Equal(ScreenCleaningEndReason.ExitKeyHeld, s.Tick(T0.AddSeconds(12)));
    }

    [Fact]
    public void FirstReasonWins()
    {
        var s = new ScreenCleaningSession(T0, 30);
        s.End(ScreenCleaningEndReason.SystemEvent);
        s.End(ScreenCleaningEndReason.FinishButton);
        Assert.Equal(ScreenCleaningEndReason.SystemEvent, s.Tick(T0.AddSeconds(31)));
        s.KeyDown(Esc, T0.AddSeconds(32));
        Assert.Equal(ScreenCleaningEndReason.SystemEvent, s.EndReason);
    }

    [Fact]
    public void Texts()
    {
        Assert.Equal("1:00", ScreenCleaningSession.CountdownText(60));
        Assert.Equal("0:42", ScreenCleaningSession.CountdownText(41.2));
        Assert.Equal("0:00", ScreenCleaningSession.CountdownText(-3));
        Assert.Equal("30 sec", ScreenCleaningDuration.HalfMinute.Title());
        Assert.Equal("5 min", ScreenCleaningDuration.FiveMinutes.Title());
    }
}

public class MonitorMathTests
{
    static readonly DateTimeOffset T0 = new(2026, 12, 19, 12, 0, 0, TimeSpan.Zero);

    [Fact]
    public void CpuLoadFromWindowsTimes()
    {
        // Kernel time includes idle: 100 ticks total, 60 idle, 30 user, 10 kernel busy.
        var a = new CpuTimes(1000, 2000, 3000);
        var b = new CpuTimes(1060, 2070, 3030);
        var (total, user, kernel) = CpuLoad.Between(a, b);
        Assert.Equal(0.4, total, 6);
        Assert.Equal(0.3, user, 6);
        Assert.Equal(0.1, kernel, 6);
        Assert.Equal((0.0, 0.0, 0.0), CpuLoad.Between(a, a));
    }

    [Fact]
    public void RatesIgnoreCounterResets()
    {
        var r = new RateCounter();
        Assert.Equal(0, r.Update(1000, T0));
        Assert.Equal(500, r.Update(2000, T0.AddSeconds(2)));
        Assert.Equal(0, r.Update(100, T0.AddSeconds(3)));
    }

    [Fact]
    public void ProcessCpuIsPerCoreAndKeyedByStartTime()
    {
        var t = new ProcessCpuTracker();
        t.Update([new ProcessTimes(10, 111, "a.exe", 0, null), new ProcessTimes(20, 222, "b.exe", 0, null)], T0);
        var next = t.Update(
        [
            new ProcessTimes(10, 111, "a.exe", 15_000_000, null),    // 1.5 s of CPU in 1 s: 150%
            new ProcessTimes(20, 999, "reused.exe", 5_000_000, null), // same PID, new process: unknown
        ], T0.AddSeconds(1));
        Assert.Equal(150, next[0].CpuPercent!.Value, 3);
        Assert.Null(next[1].CpuPercent);
    }

    [Fact]
    public void HistoryKeepsTheLastValues()
    {
        var h = new CleanAnalog.Core.Monitoring.History(3);
        foreach (var v in new double[] { 1, 2, 3, 4, 5 }) h.Add(v);
        Assert.Equal([3.0, 4, 5], h.Values);
        Assert.Equal(5, h.Max);
    }

    [Fact]
    public void ProtectedProcessesCannotBeQuit()
    {
        Assert.Equal(ProtectedProcesses.SystemReason, ProtectedProcesses.Reason(4, "System", 9999));
        Assert.Equal(ProtectedProcesses.SystemReason, ProtectedProcesses.Reason(812, "csrss.exe", 9999));
        Assert.Equal(ProtectedProcesses.SystemReason, ProtectedProcesses.Reason(812, "svchost", 9999));
        Assert.Equal("This is CleanAnalog", ProtectedProcesses.Reason(9999, "CleanAnalog.exe", 9999));
        Assert.Equal("Belongs to another user", ProtectedProcesses.Reason(5000, "notepad.exe", 9999, otherUser: true));
        Assert.Null(ProtectedProcesses.Reason(5000, "notepad.exe", 9999));
        Assert.Null(ProtectedProcesses.Reason(5000, "explorer.exe", 9999));
        Assert.True(ProtectedProcesses.NeedsWarning("explorer.exe"));
    }

    [Fact]
    public void BatteryTexts()
    {
        Assert.Equal("No battery", BatterySample.None.StatusText);
        var b = new BatterySample { Present = true, Percent = 64, Remaining = TimeSpan.FromMinutes(130), FullCapacity = 45_000, DesignCapacity = 50_000 };
        Assert.Equal("On battery, 2 h 10 min left", b.StatusText);
        Assert.Equal(0.9, b.Health!.Value, 3);
        Assert.Equal("Charging", (b with { Charging = true, OnAc = true }).StatusText);
        Assert.Equal("Charged", (b with { OnAc = true, Percent = 100 }).StatusText);
    }
}
