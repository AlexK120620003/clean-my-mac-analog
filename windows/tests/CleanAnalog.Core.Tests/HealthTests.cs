using CleanAnalog.Core.Health;
using CleanAnalog.Core.Settings;
using CleanAnalog.Core.SmartScan;

namespace CleanAnalog.Core.Tests;

public class HealthScoreTests
{
    const long GB = 1_000_000_000;
    static readonly DateTimeOffset Now = new(2026, 12, 19, 12, 0, 0, TimeSpan.Zero);

    static SmartScanSnapshot Scan(long safeJunk = 0, bool startup = false, bool maintenance = false, double ageDays = 1) => new()
    {
        StartedAt = Now.AddDays(-ageDays).AddMinutes(-2),
        FinishedAt = Now.AddDays(-ageDays),
        Areas =
        [
            new SmartScanArea { ModuleId = "junk", Title = "System Junk", SafeBytes = safeJunk, SafeCount = safeJunk > 0 ? 10 : 0, Bytes = safeJunk },
            new SmartScanArea { ModuleId = "startup", Title = "Startup Items", NeedsAttention = startup, Summary = "2 broken, the program is missing." },
            new SmartScanArea { ModuleId = "maintenance", Title = "Maintenance", NeedsAttention = maintenance },
        ],
    };

    [Fact]
    public void PerfectWhenNothingIsKnown()
    {
        var s = HealthScore.Compute(new HealthInputs { Now = Now });
        Assert.Equal(100, s.Value);
        Assert.Equal(HealthGrade.Good, s.Grade);
        Assert.Equal("No problems found", s.Summary);
    }

    [Theory]
    [InlineData(4, 500, 35, "Disk almost full")]      // under 5 GB
    [InlineData(9, 500, 35, "Disk almost full")]      // under 2 %
    [InlineData(40, 500, 20, "Low disk space")]       // under 10 %
    [InlineData(14, 100, 20, "Low disk space")]       // under 15 GB
    [InlineData(90, 500, 6, "Disk filling up")]       // under 20 %
    public void DiskPenalties(long freeGb, long totalGb, int penalty, string title)
    {
        var s = HealthScore.Compute(new HealthInputs { DiskFreeBytes = freeGb * GB, DiskTotalBytes = totalGb * GB, Now = Now });
        Assert.Equal(100 - penalty, s.Value);
        Assert.Equal(title, Assert.Single(s.Factors).Title);
    }

    [Fact]
    public void MemoryAndCpuCountOnlyWhenSustained()
    {
        var shortPressure = HealthScore.Compute(new HealthInputs { MemoryPressure = MemoryPressure.Critical, PressureSustained = 60, Now = Now });
        Assert.Equal(100, shortPressure.Value);
        var critical = HealthScore.Compute(new HealthInputs { MemoryPressure = MemoryPressure.Critical, PressureSustained = 120, Now = Now });
        Assert.Equal(75, critical.Value);
        var warning = HealthScore.Compute(new HealthInputs { MemoryPressure = MemoryPressure.Warning, PressureSustained = 300, Now = Now });
        Assert.Equal(88, warning.Value);
        var cpu = HealthScore.Compute(new HealthInputs { CpuSustained = 299, Now = Now });
        Assert.Equal(100, cpu.Value);
        Assert.Equal(90, HealthScore.Compute(new HealthInputs { CpuSustained = 300, Now = Now }).Value);
    }

    [Fact]
    public void SmartScanFactorsAndSortOrder()
    {
        var s = HealthScore.Compute(new HealthInputs
        {
            DiskFreeBytes = 40 * GB, DiskTotalBytes = 500 * GB,
            Scan = Scan(safeJunk: 12 * GB, startup: true, maintenance: true, ageDays: 15),
            Now = Now,
        });
        // 20 disk + 10 lots of junk + 5 startup + 4 old scan + 3 maintenance
        Assert.Equal(58, s.Value);
        Assert.Equal(HealthGrade.Poor, s.Grade);
        Assert.Equal(["Low disk space", "Lots of junk", "Startup items to review", "No Smart Scan in 2 weeks", "Maintenance recommended"], s.Factors.Select(f => f.Title));
        Assert.Equal(5, HealthScore.Compute(new HealthInputs { Scan = Scan(safeJunk: 6 * GB), Now = Now }).Factors.Single().Penalty);
    }

    [Fact]
    public void GradeBoundaries()
    {
        Assert.Equal(HealthGrade.Good, new HealthScore(80, []).Grade);
        Assert.Equal(HealthGrade.Fair, new HealthScore(79, []).Grade);
        Assert.Equal(HealthGrade.Fair, new HealthScore(60, []).Grade);
        Assert.Equal(HealthGrade.Poor, new HealthScore(59, []).Grade);
    }

    [Fact]
    public void MemoryPressureFromWindowsNumbers()
    {
        Assert.Equal(MemoryPressure.Normal, MemoryPressureRules.From(0.6, 0.5));
        Assert.Equal(MemoryPressure.Warning, MemoryPressureRules.From(0.86, 0.5));
        Assert.Equal(MemoryPressure.Warning, MemoryPressureRules.From(0.5, 0.9));
        Assert.Equal(MemoryPressure.Critical, MemoryPressureRules.From(0.96));
    }

    [Fact]
    public void SustainTrackerResetsOnABreak()
    {
        var t = new SustainTracker();
        Assert.Equal(0, t.Update(true, Now));
        Assert.Equal(30, t.Update(true, Now.AddSeconds(30)));
        Assert.Equal(0, t.Update(false, Now.AddSeconds(40)));
        Assert.Equal(0, t.Update(true, Now.AddSeconds(50)));
        Assert.Equal(10, t.Duration(Now.AddSeconds(60)));
    }
}

public class HealthAlertTests
{
    const long GB = 1_000_000_000;
    static readonly DateTimeOffset Now = new(2026, 12, 19, 12, 0, 0, TimeSpan.Zero);
    static readonly IReadOnlySet<HealthAlertKind> All = Enum.GetValues<HealthAlertKind>().ToHashSet();

    [Fact]
    public void ActiveAlertsUseTheScoreThresholds()
    {
        var alerts = HealthAlertRules.Active(new HealthInputs
        {
            DiskFreeBytes = 3 * GB, DiskTotalBytes = 500 * GB,
            MemoryPressure = MemoryPressure.Warning, PressureSustained = 200,
            CpuSustained = 400, CpuAverage = 0.91,
            Scan = new SmartScanSnapshot
            {
                StartedAt = Now.AddHours(-3), FinishedAt = Now.AddHours(-2),
                Areas = [new SmartScanArea { ModuleId = "junk", Title = "System Junk", SafeBytes = 7 * GB, SafeCount = 3 }],
            },
            Now = Now,
        });
        Assert.Equal(HealthAlertKind.LowDisk, alerts[0].Kind);
        Assert.Equal(AlertSeverity.Critical, alerts[0].Severity);
        Assert.Equal("System disk almost full", alerts[0].Title);
        Assert.Contains(alerts, a => a.Kind == HealthAlertKind.HighCpu && a.Detail.Contains("91%"));
        Assert.Contains(alerts, a => a.Kind == HealthAlertKind.JunkBuildup && a.Title == "7 GB of junk is safe to clean" && a.Detail.EndsWith("2 h ago"));
        Assert.Contains(alerts, a => a.Kind == HealthAlertKind.MemoryPressure && a.Severity == AlertSeverity.Warning);
    }

    [Fact]
    public void GatePostsNewAndWorseButRespectsCooldown()
    {
        var gate = new AlertGate();
        var low = new HealthAlert(HealthAlertKind.LowDisk, AlertSeverity.Warning, "Low disk space", "");
        var critical = low with { Severity = AlertSeverity.Critical };

        Assert.Single(gate.ToNotify([low], All, Now));
        Assert.Empty(gate.ToNotify([low], All, Now.AddMinutes(10)));            // still on, not new
        Assert.Single(gate.ToNotify([critical], All, Now.AddMinutes(20)));      // worse: posted at once
        Assert.Empty(gate.ToNotify([], All, Now.AddMinutes(30)));
        Assert.Empty(gate.ToNotify([low], All, Now.AddHours(2)));               // back on, inside 12 h cooldown
        Assert.Empty(gate.ToNotify([], All, Now.AddHours(3)));
        Assert.Single(gate.ToNotify([low], All, Now.AddHours(13)));             // after cooldown
    }

    [Fact]
    public void GateSkipsDisabledKindsAndSurvivesRestart()
    {
        var gate = new AlertGate();
        var junk = new HealthAlert(HealthAlertKind.JunkBuildup, AlertSeverity.Info, "x", "");
        Assert.Empty(gate.ToNotify([junk], new HashSet<HealthAlertKind> { HealthAlertKind.LowDisk }, Now));

        var first = new AlertGate();
        Assert.Single(first.ToNotify([junk], All, Now));
        var restored = AlertGate.Deserialize(first.Serialize());
        Assert.Empty(restored.ToNotify([junk], All, Now.AddDays(1)));           // 3 day cooldown kept across restart
        Assert.Empty(restored.ToNotify([], All, Now.AddDays(2)));
        Assert.Single(restored.ToNotify([junk], All, Now.AddDays(4)));
    }

    [Fact]
    public void EnabledKindsFollowSettings()
    {
        var n = new NotificationSettings { LowDisk = true, MemoryPressure = false, CpuBusy = true, NewStartupItems = false, JunkBuildup = false };
        Assert.Equal(new HashSet<HealthAlertKind> { HealthAlertKind.LowDisk, HealthAlertKind.HighCpu }, HealthAlertKinds.Enabled(n));
    }

    [Fact]
    public void DurationTexts()
    {
        Assert.Equal("45 s", DurationText.Short(45));
        Assert.Equal("5 min", DurationText.Short(300));
        Assert.Equal("3 h", DurationText.Short(3 * 3600));
        Assert.Equal("2 d", DurationText.Short(2 * 86400));
        Assert.Equal("just now", DurationText.Ago(Now, Now.AddSeconds(20)));
    }
}
