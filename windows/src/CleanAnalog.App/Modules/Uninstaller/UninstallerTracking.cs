using System.IO;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Apps;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Journal;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Startup;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace CleanAnalog.App.Modules.Uninstaller;

/// <summary>
/// The parts of Uninstaller that close the gap with driver-based uninstallers: Install Tracker v2
/// (event tracing of a setup), closing a program before it is removed, and deleting files that
/// stay in use at the next restart.
/// </summary>
public sealed partial class UninstallerViewModel
{
    // ----- close the running program -----

    /// <summary>
    /// Finds processes running from the programs' folders, asks, closes them politely and then,
    /// only if the user agrees again, ends what is left. False when the user cancelled the action.
    /// Dry run only reports.
    /// </summary>
    async Task<bool> EnsureClosedAsync(IReadOnlyList<InstalledApp> apps)
    {
        var p = AppsPlatform.Current;
        var dry = S.Settings.DryRun;
        List<RunningProcess> toClose;
        List<SkippedProcess> skipped;
        try
        {
            (toClose, skipped) = await Task.Run(() =>
            {
                var all = p.Processes.List();
                IReadOnlyList<ServiceInfo>? services = null;
                try { services = p.ServiceCatalog.All(); } catch { }
                var close = new List<RunningProcess>();
                var skip = new List<SkippedProcess>();
                foreach (var app in apps)
                {
                    var sel = ProgramProcesses.Select(all, app.InstallLocation?.TrimEnd('\\'), services, S.Env, p.Processes.CurrentSessionId, p.Processes.CurrentProcessId, p.Expand);
                    close.AddRange(sel.ToClose.Where(x => close.All(c => c.Pid != x.Pid)));
                    skip.AddRange(sel.Skipped.Where(x => skip.All(c => c.Process.Pid != x.Process.Pid)));
                }
                return (close, skip);
            });
        }
        catch { return true; } // listing processes is a convenience; the uninstall still works without it
        if (toClose.Count == 0) return true;

        var name = apps.Count == 1 ? apps[0].Name : Fmt.Count(apps.Count, "program");
        var notes = toClose.Take(10).Select(x => x.Display).ToList();
        if (toClose.Count > 10) notes.Add(L.F("and {0} more", toClose.Count - 10));
        foreach (var s in skipped.Take(4)) notes.Add(L.F("Left alone: {0}. {1}.", s.Process.Name, L.T(s.Reason)));
        if (dry) notes.Add(L.T("Dry run is on, so nothing is closed."));
        var ok = await S.Dialogs.ConfirmAsync(new ConfirmRequest
        {
            Title = L.F("Close {0} first?", name),
            Message = L.F("{0} run from its folder. Files in use cannot be removed. CleanAnalog asks each window to close, like clicking X. Save your work first.", Fmt.Count(toClose.Count, "process", "processes")),
            Notes = notes,
            ConfirmText = L.T(dry ? "Continue dry run" : "Close and continue"),
        });
        if (!ok) return false;
        if (dry)
        {
            S.Toasts.Show(L.F("Dry run: would close {0}. Nothing changed.", string.Join(", ", toClose.Select(x => x.Name).Distinct().Take(4))));
            return true;
        }

        var closer = new ProgramCloser(p.Processes);
        BusyText = L.F("Closing {0}…", name);
        var report = await closer.CloseAsync(toClose, TimeSpan.FromSeconds(8), dryRun: false);
        var ended = new List<RunningProcess>();
        var errors = new List<(RunningProcess Process, string Error)>();
        if (report.StillRunning.Count > 0)
        {
            var force = await S.Dialogs.ConfirmAsync(new ConfirmRequest
            {
                Title = L.F("End {0}?", Fmt.Count(report.StillRunning.Count, "process", "processes")),
                Message = L.T("They did not close or have no window. Ending them loses any unsaved work in them."),
                Notes = report.StillRunning.Select(x => x.Display).Take(10).ToList(),
                ConfirmText = L.T("End them"),
                CancelText = L.T("Leave them running"),
                Destructive = true,
            });
            if (force)
            {
                var r = await Task.Run(() => closer.ForceEnd(report.StillRunning, dryRun: false));
                ended.AddRange(r.Closed);
                errors.AddRange(r.Errors);
            }
        }
        S.Journal.Append(new OperationRecord
        {
            Module = "uninstaller", Mode = "action", Succeeded = report.Closed.Count + ended.Count, Failed = errors.Count,
            Paths = report.Closed.Concat(ended).Select(x => $"{x.Name} ({x.Pid})").ToList(),
            Errors = errors.Select(e => new OperationError($"{e.Process.Name} ({e.Process.Pid})", e.Error)).ToList(),
            Title = "Close " + name,
        });
        BusyText = "";
        var left = report.StillRunning.Count - ended.Count;
        if (left > 0) S.Toasts.Show(L.F("{0} still running. Files they use can be deleted at the next restart.", Fmt.Count(left, "process", "processes")), isError: true);
        return true;
    }

    // ----- Install Tracker v2 -----

    /// <summary>
    /// Traces the setup with Windows event tracing. False when tracing is not available (the user
    /// declined administrator rights, or the helper failed), so the caller falls back to snapshots.
    /// </summary>
    async Task<bool> TraceInstallAsync(string setup, string file, CommandParts cmd)
    {
        var p = AppsPlatform.Current;
        var dir = Path.Combine(S.ModuleDataDir("uninstaller"), "traces");
        Directory.CreateDirectory(dir);
        var log = Path.Combine(dir, $"trace-{DateTime.Now:yyyyMMdd-HHmmss}-{Guid.NewGuid().ToString("N")[..6]}.jsonl");
        BusyText = L.T("Listing services and tasks…");
        var before = await Task.Run(async () => InstallTracker.TakeLists(await TrackerSourcesAsync(), CancellationToken.None));
        BusyText = L.T("Starting Install Tracker. Windows asks for administrator rights…");
        var start = await p.Tracer.StartAsync(log);
        if (!start.Ready)
        {
            var why = start.Declined ? L.T("No administrator rights for Install Tracker") : start.Error is { } e ? L.T(e.TrimEnd('.')) : L.T("Install Tracker did not start");
            S.Toasts.Show(L.F("{0}. Using snapshots instead.", why));
            return false;
        }
        using var session = start.Session!;
        var (pid, exited, error) = p.TrackedInstaller.Start(cmd);
        if (pid == null)
        {
            await session.StopAsync(TimeSpan.FromSeconds(10));
            S.Toasts.Error(L.F("{0} did not run. {1}", file, error is { } err ? L.T(err) : ""));
            return true;
        }
        session.SetRoot(pid.Value);
        BusyText = L.F("{0} is running. Install Tracker records what it creates…", file);
        await exited;

        // Setups often hand work to Windows Installer or child processes: wait until the tracer sees the whole tree end.
        BusyText = L.T("Waiting for the setup to finish its work…");
        for (int i = 0; i < 120 && !session.Stopped; i++) await Task.Delay(250);
        if (!session.Stopped)
        {
            var done = await S.Dialogs.ConfirmAsync(new ConfirmRequest
            {
                Title = L.T("Has the setup finished?"),
                Message = L.T("Its first window closed, but parts of it are still running. When it is completely done, stop tracking and save what it created."),
                ConfirmText = L.T("Done, save"),
                CancelText = L.T("Stop without saving"),
            });
            if (!done)
            {
                await session.StopAsync(TimeSpan.FromSeconds(20));
                S.Toasts.Show(L.T("Tracking stopped. Nothing was saved."));
                return true;
            }
        }
        BusyText = L.T("Reading what the setup created…");
        await session.StopAsync(TimeSpan.FromSeconds(20));
        var events = await Task.Run(session.ReadEvents);
        var after = await Task.Run(async () => InstallTracker.TakeLists(await TrackerSourcesAsync(), CancellationToken.None));
        var lists = InstallTracker.Diff(before, after, S.Env);
        var record = await Task.Run(() => InstallTraceReducer.Reduce(events, new ReduceOptions
        {
            Env = S.Env,
            RootPid = pid,
            OwnDataDir = S.DataDir,
            PathExists = x => File.Exists(x) || Directory.Exists(x),
            KeyExists = k => p.Registry.SubKeyNames(k.Hive, k.Path, k.View) != null,
        }).WithLists(lists));

        var snap = await Task.Run(() => Read(CancellationToken.None));
        var news = snap.Apps.Where(a => lists.NewPrograms.Contains(a.Id, StringComparer.OrdinalIgnoreCase)).ToList();
        if (news.Count == 0)
        {
            Apply(snap);
            S.Toasts.Show(L.F("No new program appeared in Installed apps, so nothing was saved ({0} seen).", Fmt.Count(record.Count, "change")));
            return true;
        }
        var diff = record.ToDiff(news.Select(n => n.Id).ToList());
        foreach (var a in news)
            Tracked.Save(new TrackedInstall { AppId = a.Id, Name = a.Name, Installer = setup, Diff = diff, Method = "trace", Record = record });
        S.Journal.Append(new OperationRecord
        {
            Module = "uninstaller", Mode = "action", Succeeded = 1, Paths = [setup],
            Title = "Install and track (event tracing) " + string.Join(", ", news.Select(n => n.Name)),
        });
        Apply(await Task.Run(() => Read(CancellationToken.None)), news[0].Id);
        var names = string.Join(", ", news.Select(n => n.Name));
        var tracked = record.AddedValues.Count > 0
            ? L.F("Tracked {0}: {1} recorded, including {2} added to existing registry keys. Uninstalling it later removes exactly these.", names, Fmt.Count(record.Count, "item"), Fmt.Count(record.AddedValues.Count, "value"))
            : L.F("Tracked {0}: {1} recorded. Uninstalling it later removes exactly these.", names, Fmt.Count(record.Count, "item"));
        var lost = record.Lost > 0 ? " " + L.T("Some events were lost, so the record may be incomplete.") : "";
        S.Toasts.Show(tracked + lost, seconds: 10);
        return true;
    }

    // ----- deletion at restart -----

    static PendingRebootStore RestartStore => new(Path.Combine(S.ModuleDataDir("uninstaller"), "pending-restart.json"));

    [ObservableProperty] bool _hasPendingRestart;
    [ObservableProperty] string _pendingRestartText = "";

    /// <summary>Reads our list against what Windows has scheduled; reports what a restart removed.</summary>
    async Task RefreshPendingAsync()
    {
        try
        {
            var p = AppsPlatform.Current;
            var store = RestartStore;
            var (pending, removed, notRemoved) = await Task.Run(() =>
            {
                var items = store.Load();
                if (items.Count == 0) return (items, (IReadOnlyList<PendingRebootItem>)[], (IReadOnlyList<PendingRebootItem>)[]);
                var r = PendingRebootStore.Reconcile(items, p.RebootDeletes.ReadScheduled(), x => File.Exists(x) || Directory.Exists(x));
                if (r.Removed.Count + r.NotRemoved.Count > 0) store.Save(r.Pending);
                return (r.Pending, r.Removed, r.NotRemoved);
            });
            if (removed.Count + notRemoved.Count > 0)
            {
                S.Journal.Append(new OperationRecord
                {
                    Module = "uninstaller", Mode = "action", Succeeded = removed.Count, Failed = notRemoved.Count,
                    Paths = removed.Select(i => i.Path).ToList(),
                    Errors = notRemoved.Select(i => new OperationError(i.Path, "Still there after restart")).ToList(),
                    Title = "Deleted at restart",
                });
                S.Toasts.Show(notRemoved.Count == 0 ? L.F("Deleted at restart: {0}.", Fmt.Count(removed.Count, "item"))
                    : L.F("Deleted at restart: {0}. {1} still there (Windows could not delete them, or the deletion was cancelled).", removed.Count, notRemoved.Count), isError: notRemoved.Count > 0);
            }
            HasPendingRestart = pending.Count > 0;
            PendingRestartText = pending.Count == 0 ? "" : L.F("{0} will be removed after restart ({1}): {2}", Fmt.Count(pending.Count, "item"), Fmt.Bytes(pending.Sum(i => i.SizeBytes)),
                string.Join(", ", pending.Take(3).Select(i => Path.GetFileName(i.Path))) + (pending.Count > 3 ? "…" : ""));
        }
        catch { HasPendingRestart = false; }
    }

    /// <summary>
    /// After a removal: items that were in use can be deleted at the next restart. That is
    /// permanent, so it needs its own confirmation, and only the scan's high-confidence (or
    /// tracked) files allowed by the safety policy qualify. Dry run only reports.
    /// </summary>
    async Task OfferRestartDeleteAsync(TraceRemovalReport report, IReadOnlyList<AppTrace> selected, string name)
    {
        var p = AppsPlatform.Current;
        IReadOnlyList<AppTrace> busy = report.DryRun
            ? await Task.Run(() => selected.Where(t => t.IsFile && SafeInUse(p, t.Target)).ToList())
            : report.Outcomes.Where(TraceRemover.IsInUse).Select(o => o.Trace).ToList();
        if (busy.Count == 0) return;
        var folder = _traceApps.Count == 1 ? _traceApps[0].InstallLocation?.TrimEnd('\\') : null;
        var scanned = Leftovers.Select(l => l.Trace).ToList();
        var plan = await Task.Run(() => RebootDeletePlanner.Plan(busy.Select(t => new RebootCandidate(t, name, folder)).ToList(), scanned, S.Policy, S.Env));
        if (report.DryRun)
        {
            S.Toasts.Show(L.F("Dry run: {0} in use. {1} could be deleted at the next restart. Nothing changed.", Fmt.Count(busy.Count, "item"), plan.Items.Count), seconds: 10);
            return;
        }
        if (plan.Items.Count == 0)
        {
            S.Toasts.Show(L.F("{0} in use and not removed. Close the program and try again.", Fmt.Count(busy.Count, "item")), isError: true);
            return;
        }
        var notes = plan.Items.Take(12).Select(i => i.Path + (i.SizeBytes > 0 ? $" ({Fmt.Bytes(i.SizeBytes)})" : "")).ToList();
        if (plan.Items.Count > 12) notes.Add(L.F("and {0} more", plan.Items.Count - 12));
        foreach (var (path, why) in plan.Refused.Take(3)) notes.Add(L.F("Not offered: {0}. {1}.", Path.GetFileName(path), L.T(why.TrimEnd('.'))));
        notes.Add(L.T("Until you restart, you can cancel this in Uninstaller."));
        notes.Add(L.T("Windows asks for administrator rights."));
        var ok = await S.Dialogs.ConfirmAsync(new ConfirmRequest
        {
            Title = L.F("Delete {0} at the next restart?", Fmt.Count(plan.Items.Count, "item")),
            Message = L.T("They are in use, so they could not go to the Recycle Bin. Windows can delete them early in the next restart. "
                + "This is permanent: they skip the Recycle Bin and cannot be restored."),
            Notes = notes,
            ConfirmText = L.T("Delete at restart"),
            CancelText = L.T("Not now"),
            Destructive = true,
        });
        if (!ok) return;
        IsBusy = true;
        BusyText = L.T("Scheduling deletion at restart…");
        try
        {
            var entries = plan.Items.SelectMany(i => i.Entries).ToList();
            var err = await p.RebootDeletes.ScheduleAsync(entries);
            var ops = await Task.Run(p.RebootDeletes.ReadScheduled);
            var taken = plan.Items.Where(i => PendingRenameOps.CountScheduled(ops, i.Entries) > 0).ToList();
            if (taken.Count > 0) RestartStore.Add(taken);
            S.Journal.Append(new OperationRecord
            {
                Module = "uninstaller", Mode = "action", Succeeded = taken.Count, Failed = plan.Items.Count - taken.Count,
                Paths = taken.Select(i => i.Path).ToList(),
                Errors = err == null ? [] : [new OperationError("restart", err)],
                Title = $"Schedule deletion at restart ({name})",
            });
            if (taken.Count == 0) S.Toasts.Error(err != null ? L.F("Nothing was scheduled: {0}.", L.T(err.TrimEnd('.'))) : L.T("Nothing was scheduled."));
            else S.Toasts.Show(L.F("{0} will be removed after restart.", Fmt.Count(taken.Count, "item")) + (taken.Count < plan.Items.Count ? " " + L.F("{0} could not be scheduled.", plan.Items.Count - taken.Count) : ""),
                L.T("Cancel"), () => _ = CancelRestartDeletesAsync(), seconds: 12);
        }
        finally { IsBusy = false; BusyText = ""; }
        await RefreshPendingAsync();
    }

    static bool SafeInUse(AppsPlatform p, string path)
    {
        try { return p.InUse(path); } catch { return false; }
    }

    [RelayCommand]
    async Task CancelRestartDeletesAsync()
    {
        var p = AppsPlatform.Current;
        var store = RestartStore;
        var items = store.Load();
        if (items.Count == 0) { await RefreshPendingAsync(); return; }
        var ok = await S.Dialogs.ConfirmAsync(new ConfirmRequest
        {
            Title = L.T("Cancel deletion at restart?"),
            Message = L.F("The {0} stay on the PC. Only CleanAnalog's own entries are taken out of the restart list.", Fmt.Count(items.Count, "item")),
            Notes = [.. items.Take(10).Select(i => i.Path), L.T("Windows asks for administrator rights.")],
            ConfirmText = L.T("Cancel deletion"),
            CancelText = L.T("Keep"),
        });
        if (!ok) return;
        IsBusy = true;
        BusyText = L.T("Cancelling deletion at restart…");
        try
        {
            var err = await p.RebootDeletes.CancelAsync(items.SelectMany(i => i.Entries).ToList());
            var ops = await Task.Run(p.RebootDeletes.ReadScheduled);
            var cancelled = items.Where(i => PendingRenameOps.CountScheduled(ops, i.Entries) == 0).ToList();
            store.Remove(cancelled);
            S.Journal.Append(new OperationRecord
            {
                Module = "uninstaller", Mode = "action", Succeeded = cancelled.Count, Failed = items.Count - cancelled.Count,
                Paths = cancelled.Select(i => i.Path).ToList(),
                Errors = err == null ? [] : [new OperationError("restart", err)],
                Title = "Cancel deletion at restart",
            });
            if (cancelled.Count == items.Count) S.Toasts.Show(L.F("Cancelled. {0} will stay.", Fmt.Count(cancelled.Count, "item")));
            else S.Toasts.Error(err != null ? L.F("Cancelled {0} of {1}: {2}.", cancelled.Count, items.Count, L.T(err.TrimEnd('.'))) : L.F("Cancelled {0} of {1}.", cancelled.Count, items.Count));
        }
        finally { IsBusy = false; BusyText = ""; }
        await RefreshPendingAsync();
    }
}
