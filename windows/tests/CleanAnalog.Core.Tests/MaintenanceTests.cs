using CleanAnalog.Core.Journal;
using CleanAnalog.Core.Maintenance;
using CleanAnalog.Core.Services;

namespace CleanAnalog.Core.Tests;

public class MaintenanceTests
{
    static readonly MaintenanceContext Ctx = new('C', @"C:\Users\alex", @"C:\Windows\System32", @"C:\Windows");

    sealed class FakeStepRunner(Func<MaintenanceStep, CommandResult>? answer = null) : IMaintenanceRunner
    {
        public List<MaintenanceStep> Ran { get; } = [];
        public Task<CommandResult> RunAsync(MaintenanceStep step, CancellationToken ct = default)
        {
            Ran.Add(step);
            return Task.FromResult(answer?.Invoke(step) ?? new CommandResult(0, "ok", ""));
        }
    }

    [Fact]
    public void EveryTaskHasStepsAndAdminTasksUseOnlyThePrivilegedList()
    {
        foreach (var task in MaintenanceCatalog.All)
        {
            var steps = MaintenanceCatalog.Steps(task.Id, Ctx);
            Assert.NotEmpty(steps);
            if (task.RequiresAdmin) Assert.All(steps, s => Assert.IsType<ElevatedStep>(s));
            else Assert.All(steps, s => Assert.IsType<PlainStep>(s));
        }
        Assert.Equal(Enum.GetValues<MaintenanceTaskId>().Length, MaintenanceCatalog.All.Count);
    }

    [Fact]
    public void CommandLines()
    {
        var dns = Assert.IsType<PlainStep>(Assert.Single(MaintenanceCatalog.Steps(MaintenanceTaskId.FlushDns, Ctx)));
        Assert.Equal(@"C:\Windows\System32\ipconfig.exe", dns.FileName);
        Assert.Equal(["/flushdns"], dns.Args);

        var icons = Assert.IsType<PlainStep>(Assert.Single(MaintenanceCatalog.Steps(MaintenanceTaskId.RebuildIconCache, Ctx)));
        Assert.Equal("ie4uinit.exe -show", icons.Display);

        var explorer = MaintenanceCatalog.Steps(MaintenanceTaskId.RestartExplorer, Ctx).Cast<PlainStep>().ToList();
        Assert.Equal("taskkill.exe /f /im explorer.exe", explorer[0].Display);
        Assert.True(explorer[1].Detached);
        Assert.Equal(@"C:\Windows\explorer.exe", explorer[1].FileName);

        var vss = Assert.IsType<ElevatedStep>(Assert.Single(MaintenanceCatalog.Steps(MaintenanceTaskId.RestorePoints, Ctx)));
        Assert.Equal("vss-delete-oldest", vss.Command.Id);
        Assert.Contains("/for=C:", vss.Command.Args);
        Assert.Contains("/oldest", vss.Command.Args);

        var net = MaintenanceCatalog.Steps(MaintenanceTaskId.ResetNetwork, Ctx).Cast<ElevatedStep>().Select(s => s.Command.Id);
        Assert.Equal(["winsock-reset", "ip-reset"], net);

        var perms = Assert.IsType<ElevatedStep>(Assert.Single(MaintenanceCatalog.Steps(MaintenanceTaskId.ResetProfilePermissions, Ctx)));
        Assert.Equal(@"C:\Users\alex", perms.Command.Args[0]);
    }

    [Fact]
    public void RecommendsOnlyWhenTheDiskIsTight()
    {
        const long GB = 1_000_000_000;
        Assert.Empty(MaintenanceAdvisor.Recommend(100 * GB, 500 * GB, 5));
        Assert.Empty(MaintenanceAdvisor.Recommend(null, null, 5));
        Assert.Equal(new HashSet<MaintenanceTaskId> { MaintenanceTaskId.ComponentCleanup }, MaintenanceAdvisor.Recommend(50 * GB, 500 * GB, null));
        Assert.Equal(new HashSet<MaintenanceTaskId> { MaintenanceTaskId.ComponentCleanup, MaintenanceTaskId.RestorePoints }, MaintenanceAdvisor.Recommend(50 * GB, 500 * GB, 4));
        Assert.Equal("No task is recommended right now.", MaintenanceAdvisor.Summary(new HashSet<MaintenanceTaskId>(), null));
    }

    [Fact]
    public async Task DryRunOnlyReportsAndJournals()
    {
        var dir = Path.Combine(Path.GetTempPath(), "ca-maint-" + Guid.NewGuid().ToString("N")[..8]);
        try
        {
            var journal = new OperationJournal(Path.Combine(dir, "ops.jsonl"));
            var runner = new FakeStepRunner();
            var exec = new MaintenanceExecutor(runner, journal);
            var task = MaintenanceCatalog.Get(MaintenanceTaskId.FlushDns);
            var outcome = await exec.RunAsync(task, MaintenanceCatalog.Steps(task.Id, Ctx), dryRun: true);
            Assert.Equal(MaintenanceOutcomeKind.DryRun, outcome.Kind);
            Assert.Empty(runner.Ran);
            Assert.Equal(["ipconfig.exe /flushdns"], outcome.Commands);
            var rec = Assert.Single(journal.ReadAll());
            Assert.True(rec.DryRun);
            Assert.Equal("maintenance", rec.Module);
            Assert.Equal("Flush DNS cache", rec.Title);
        }
        finally { try { Directory.Delete(dir, true); } catch { } }
    }

    [Fact]
    public async Task UacCancelStopsTheTaskAndFailuresAreReported()
    {
        var dir = Path.Combine(Path.GetTempPath(), "ca-maint-" + Guid.NewGuid().ToString("N")[..8]);
        try
        {
            var journal = new OperationJournal(Path.Combine(dir, "ops.jsonl"));
            var cancel = new FakeStepRunner(_ => new CommandResult(1223, "", "Cancelled"));
            var task = MaintenanceCatalog.Get(MaintenanceTaskId.ResetNetwork);
            var r = await new MaintenanceExecutor(cancel, journal).RunAsync(task, MaintenanceCatalog.Steps(task.Id, Ctx), false);
            Assert.Equal(MaintenanceOutcomeKind.Cancelled, r.Kind);
            Assert.Single(cancel.Ran);   // the second command never runs

            var fail = new FakeStepRunner(_ => new CommandResult(5, "", "Access is denied."));
            var dns = MaintenanceCatalog.Get(MaintenanceTaskId.FlushDns);
            var f = await new MaintenanceExecutor(fail, journal).RunAsync(dns, MaintenanceCatalog.Steps(dns.Id, Ctx), false);
            Assert.Equal(MaintenanceOutcomeKind.Failed, f.Kind);
            Assert.Contains("Access is denied", f.Message);

            // Explorer restart tolerates taskkill finding nothing to kill.
            var noExplorer = new FakeStepRunner(s => s is PlainStep { Detached: false } ? new CommandResult(128, "", "not found") : new CommandResult(0, "", ""));
            var restart = MaintenanceCatalog.Get(MaintenanceTaskId.RestartExplorer);
            var ok = await new MaintenanceExecutor(noExplorer, journal).RunAsync(restart, MaintenanceCatalog.Steps(restart.Id, Ctx), false);
            Assert.Equal(MaintenanceOutcomeKind.Done, ok.Kind);
            Assert.Equal(2, noExplorer.Ran.Count);
        }
        finally { try { Directory.Delete(dir, true); } catch { } }
    }

    [Fact]
    public void ParsesVssadminOutput()
    {
        const string sample = """
            vssadmin 1.1 - Volume Shadow Copy Service administrative command-line tool
            (C) Copyright 2001-2013 Microsoft Corp.

            Contents of shadow copy set ID: {0b1a7f6e-8a4e-4f1e-9a51-1c2f3d4e5f60}
               Contained 1 shadow copies at creation time: 12/1/2026 3:00:12 AM
                  Shadow Copy ID: {11111111-2222-3333-4444-555555555555}
                     Original Volume: (C:)\\?\Volume{aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee}\
                     Shadow Copy Volume: \\?\GLOBALROOT\Device\HarddiskVolumeShadowCopy1
                     Type: ClientAccessibleWriters

            Contents of shadow copy set ID: {2b1a7f6e-8a4e-4f1e-9a51-1c2f3d4e5f60}
               Contained 1 shadow copies at creation time: 12/8/2026 3:00:12 AM
                  Shadow Copy ID: {66666666-2222-3333-4444-555555555555}
                     Original Volume: (C:)\\?\Volume{aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee}\

            Contents of shadow copy set ID: {3b1a7f6e-8a4e-4f1e-9a51-1c2f3d4e5f60}
               Contained 1 shadow copies at creation time: 12/9/2026 3:00:12 AM
                  Shadow Copy ID: {77777777-2222-3333-4444-555555555555}
                     Original Volume: (D:)\\?\Volume{ffffffff-bbbb-cccc-dddd-eeeeeeeeeeee}\
            """;
        Assert.Equal(2, ShadowCopyParser.Count(sample, 'C'));
        Assert.Equal(1, ShadowCopyParser.Count(sample, 'd'));
        Assert.Equal(0, ShadowCopyParser.Count("vssadmin 1.1\nNo items found that satisfy the query.", 'C'));
        Assert.Null(ShadowCopyParser.Count("Error: You don't have the correct permissions to run this command.", 'C'));
        Assert.Null(ShadowCopyParser.Count("", 'C'));
    }
}
