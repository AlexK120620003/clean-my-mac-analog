using System.IO;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Apps;
using CleanAnalog.Core.Paths;

namespace CleanAnalog.App.Modules.Uninstaller;

/// <summary>
/// Demo fakes for Install Tracker v2, closing running programs and deletion at restart. They
/// write a pretend trace log, list pretend processes and edit the demo registry only.
/// </summary>
public static class AppsDemoTracing
{
    public const int SetupPid = 9100;
    const int ExplorerPid = 1200;
    const int InstallerServicePid = 880;

    /// <summary>The trace log a demo session writes into (one at a time).</summary>
    internal sealed class Bus
    {
        public string? File;
        public readonly object Lock = new();
        public long Clock;
        public void Write(TraceEvent e)
        {
            lock (Lock)
            {
                if (File == null) return;
                System.IO.File.AppendAllText(File, TraceLog.Line(e with { Time = Clock += 7 }) + Environment.NewLine);
            }
        }
    }

    public sealed class DemoTracer(PathEnvironment env) : IInstallTracer
    {
        internal readonly Bus Log = new();
        internal bool SetupDone;

        public async Task<TracerStart> StartAsync(string outputFile, CancellationToken ct = default)
        {
            await Task.Delay(700, ct);
            Directory.CreateDirectory(Path.GetDirectoryName(outputFile)!);
            File.WriteAllText(outputFile, "");
            lock (Log.Lock) { Log.File = outputFile; Log.Clock = 0; }
            SetupDone = false;
            Log.Write(new TraceEvent { Op = TraceOps.Running, Pid = ExplorerPid, Image = "explorer.exe" });
            Log.Write(new TraceEvent { Op = TraceOps.Running, Pid = InstallerServicePid, Image = "msiexec.exe" });
            Log.Write(new TraceEvent { Op = TraceOps.Ready });
            return new TracerStart(new Session(this, outputFile), false, null);
        }

        sealed class Session(DemoTracer tracer, string file) : ITraceSession
        {
            public void SetRoot(int pid) => tracer.Log.Write(new TraceEvent { Op = TraceOps.Root, Pid = pid });
            public bool Stopped => tracer.SetupDone;
            public Task StopAsync(TimeSpan timeout)
            {
                tracer.Log.Write(new TraceEvent { Op = TraceOps.End, Lost = 0 });
                lock (tracer.Log.Lock) tracer.Log.File = null;
                return Task.CompletedTask;
            }
            public IReadOnlyList<TraceEvent> ReadEvents() => TraceLog.Read(file);
            public void Dispose()
            {
                lock (tracer.Log.Lock) if (tracer.Log.File == file) tracer.Log.File = null;
                try { File.Delete(file); } catch { }
            }
        }

        /// <summary>What a real tracer would have seen while <see cref="AppsDemo.DemoInstaller"/> ran, plus noise it must filter.</summary>
        internal void WriteInstall()
        {
            var folder = Path.Combine(env.ProgramFiles, "NotepadNext");
            var temp = Path.Combine(env.LocalAppData, "Temp", "nsq8F21.tmp");
            var setup = Path.Combine(env.Downloads, "NotepadNext-v0.9-Installer.exe");
            void F(int pid, string op, string path, bool dir = false) => Log.Write(new TraceEvent { Op = op, Pid = pid, Path = path, IsDirectory = dir ? true : null });
            void K(int pid, string key) => Log.Write(new TraceEvent { Op = TraceOps.KeyCreate, Pid = pid, Key = key });
            void V(int pid, string key, string name, bool existed) => Log.Write(new TraceEvent { Op = TraceOps.ValueSet, Pid = pid, Key = key, Value = name, ValueType = 1, Existed = existed });

            Log.Write(new TraceEvent { Op = TraceOps.Start, Pid = SetupPid, ParentPid = ExplorerPid, Image = setup });
            // Unpacks itself to Temp and cleans up afterwards: not recorded.
            F(SetupPid, TraceOps.FileCreate, temp, dir: true);
            F(SetupPid, TraceOps.FileCreate, Path.Combine(temp, "System.dll"));
            F(SetupPid, TraceOps.FileCreate, Path.Combine(env.Windows, "Prefetch", "NOTEPADNEXT-V0.9-INSTA-1A2B3C4D.pf"));
            F(SetupPid, TraceOps.FileCreate, folder, dir: true);
            F(SetupPid, TraceOps.FileCreate, Path.Combine(folder, "NotepadNext.exe"));
            F(SetupPid, TraceOps.FileCreate, Path.Combine(folder, "uninstall.exe"));
            F(SetupPid, TraceOps.FileCreate, Path.Combine(folder, "plugins"), dir: true);
            F(SetupPid, TraceOps.FileCreate, Path.Combine(folder, "plugins", "markdown.dll"));
            F(SetupPid, TraceOps.FileCreate, Path.Combine(FolderIndex.StartMenu(env), "Notepad Next.lnk"));
            F(SetupPid, TraceOps.FileCreate, Path.Combine(env.Desktop, "Notepad Next.lnk"));

            var uninstall = @"HKLM\" + UninstallEntryParser.UninstallPath + @"\NotepadNext";
            K(SetupPid, uninstall);
            foreach (var n in new[] { "DisplayName", "Publisher", "DisplayVersion", "InstallLocation", "DisplayIcon", "UninstallString" }) V(SetupPid, uninstall, n, false);
            K(SetupPid, @"HKCU\Software\Classes\NotepadNext.txt");
            K(SetupPid, @"HKCU\Software\Classes\NotepadNext.txt\shell\open\command");
            // Values added to keys that already existed: only these values are removed later.
            V(SetupPid, @"HKCU\Software\Microsoft\Windows\CurrentVersion\Run", "NotepadNextTray", false);
            V(SetupPid, @"HKCU\Software\Classes\.txt\OpenWithProgids", "NotepadNext.txt", false);
            // Changed, not added: left alone.
            V(SetupPid, @"HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced", "Start_TrackDocs", true);

            // The setup's first run of the program writes its settings.
            Log.Write(new TraceEvent { Op = TraceOps.Start, Pid = SetupPid + 40, ParentPid = SetupPid, Image = Path.Combine(folder, "NotepadNext.exe") });
            F(SetupPid + 40, TraceOps.FileCreate, Path.Combine(env.RoamingAppData, "NotepadNext"), dir: true);
            F(SetupPid + 40, TraceOps.FileCreate, Path.Combine(env.RoamingAppData, "NotepadNext", "NotepadNext.ini"));
            K(SetupPid + 40, @"HKCU\Software\NotepadNext");
            K(SetupPid + 40, @"HKCU\Software\NotepadNext\NotepadNext");
            Log.Write(new TraceEvent { Op = TraceOps.Stop, Pid = SetupPid + 40 });

            // Another program working at the same time: not recorded.
            Log.Write(new TraceEvent { Op = TraceOps.Start, Pid = 9300, ParentPid = ExplorerPid, Image = Path.Combine(env.LocalAppData, "Microsoft", "OneDrive", "OneDrive.exe") });
            F(9300, TraceOps.FileCreate, Path.Combine(env.LocalAppData, "Microsoft", "OneDrive", "logs", "SyncDiagnostics.log"));

            F(SetupPid, TraceOps.FileDelete, Path.Combine(temp, "System.dll"));
            F(SetupPid, TraceOps.FileDelete, temp);
            Log.Write(new TraceEvent { Op = TraceOps.Stop, Pid = SetupPid });
        }
    }

    /// <summary>Runs the demo installer as "process 9100" and feeds the demo tracer.</summary>
    public sealed class DemoTrackedLauncher(AppsDemo.DemoInstaller installer, DemoTracer tracer) : ITrackedLauncher
    {
        public (int? Pid, Task<int?> Exited, string? Error) Start(CommandParts command)
        {
            var run = Task.Run(async () =>
            {
                var (code, _) = await installer.RunAsync(command);
                tracer.WriteInstall();
                await Task.Delay(800);
                tracer.SetupDone = true;
                return code;
            });
            return (SetupPid, run, null);
        }
    }

    /// <summary>
    /// Pretend running processes. Obsidian closes when asked; its helper has no window and
    /// refuses to end (so its folder stays in use and can be deleted at restart).
    /// </summary>
    public sealed class DemoProcessControl(PathEnvironment env) : IProcessControl
    {
        readonly object _lock = new();
        readonly HashSet<int> _gone = [];
        readonly DateTimeOffset _boot = DateTimeOffset.Now.AddHours(-3);

        public int CurrentSessionId => 1;
        public int CurrentProcessId => Environment.ProcessId;

        IEnumerable<RunningProcess> All()
        {
            RunningProcess P(int pid, string image, int session = 1, string? title = null, bool critical = false) => new()
            {
                Pid = pid, Name = Path.GetFileName(image), ImagePath = image, SessionId = session, HasWindow = title != null, WindowTitle = title,
                IsCritical = critical, Started = _boot.AddMinutes(pid % 97),
            };
            yield return P(4, "System", 0, critical: true) with { ImagePath = null };
            yield return P(ExplorerPid, Path.Combine(env.Windows, "explorer.exe"));
            yield return P(4120, Path.Combine(env.ProgramFiles, "Obsidian", "Obsidian.exe"), title: "My vault - Obsidian");
            yield return P(4188, Path.Combine(env.ProgramFiles, "Obsidian", "resources", "Obsidian Helper.exe"));
            yield return P(5200, Path.Combine(env.LocalAppData, "Discord", "app-1.0.9205", "Discord.exe"), title: "Discord");
            yield return P(3010, Path.Combine(env.ProgramFilesX86, "Zoom", "CptService.exe"), session: 0);
            yield return P(7300, Path.Combine(env.LocalAppData, "slack", "slack.exe"), session: 2, title: "Slack");
            var nn = Path.Combine(env.ProgramFiles, "NotepadNext", "NotepadNext.exe");
            if (File.Exists(nn)) yield return P(6100, nn, title: "Notepad Next");
        }

        public IReadOnlyList<RunningProcess> List() { lock (_lock) return All().Where(p => !_gone.Contains(p.Pid)).ToList(); }
        public RunningProcess? Find(int pid) => List().FirstOrDefault(p => p.Pid == pid);

        public bool RequestClose(int pid)
        {
            if (Find(pid) is not { HasWindow: true }) return false;
            lock (_lock) _gone.Add(pid);
            return true;
        }

        public string? Kill(int pid)
        {
            if (pid == 4188) return "Access is denied";
            lock (_lock) _gone.Add(pid);
            return null;
        }

        /// <summary>A demo file is in use while a demo process runs from inside it.</summary>
        public bool InUse(string path) =>
            List().Any(p => p.ImagePath != null && PathUtil.IsSameOrInside(p.ImagePath, path));
    }

    /// <summary>The demo registry's PendingFileRenameOperations, edited as the helper would.</summary>
    public static CleanAnalog.Core.Services.CommandResult RebootDeletes(MemoryRegistry reg, string listFile, bool add)
    {
        if (!PathUtil.IsStrictlyInside(listFile, AppServices.Current.DataDir) || RebootList.Load(listFile) is not { } list)
            return new(2, "", "Bad list");
        var current = reg.Values(RegHive.LocalMachine, PendingRenameOps.KeyPath, RegView.Registry64)?.GetValueOrDefault(PendingRenameOps.ValueName) as string[];
        string[] next;
        if (add)
        {
            var ops = PendingRenameOps.Parse(current).ToList();
            ops.AddRange(list.Entries.Select(e => new PendingRenameOps.Op(PendingRenameOps.ToNt(e), "")));
            next = PendingRenameOps.Format(ops);
        }
        else next = PendingRenameOps.RemoveDeletes(current, list.Entries).Result;
        if (next.Length == 0) reg.DeleteValue(RegHive.LocalMachine, PendingRenameOps.KeyPath, PendingRenameOps.ValueName, RegView.Registry64);
        else reg.Key(RegHive.LocalMachine, PendingRenameOps.KeyPath, RegView.Registry64, new Dictionary<string, object?> { [PendingRenameOps.ValueName] = next });
        return new(0, "", "");
    }
}
