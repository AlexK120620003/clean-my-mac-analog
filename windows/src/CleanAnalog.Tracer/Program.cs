using System.Diagnostics;
using System.Security.Principal;
using CleanAnalog.Core.Apps;

namespace CleanAnalog.Tracer;

/// <summary>
/// CleanAnalog's elevated helper. Every argument is checked again here, whatever the caller
/// checked. Exit codes: 0 done, 2 bad arguments, 3 not elevated or not supported, 4 failed,
/// 5 some entries failed.
/// </summary>
static class Program
{
    static int Main(string[] args)
    {
        try
        {
            if (args.Length == 0) return Usage();
            if (!IsElevated()) { Console.Error.WriteLine("Run as administrator."); return 3; }
            var opts = Options(args.Skip(1).ToArray());
            return args[0] switch
            {
                "trace" => TraceCommand.Run(opts),
                "pending-add" => PendingCommand.Add(opts),
                "pending-remove" => PendingCommand.Remove(opts),
                _ => Usage(),
            };
        }
        catch (ArgumentException ex) { Console.Error.WriteLine(ex.Message); return 2; }
        catch (Exception ex) { Console.Error.WriteLine(ex.Message); return 4; }
    }

    static int Usage()
    {
        Console.Error.WriteLine("CleanAnalog.Tracer trace --out <file.jsonl> --stop <event> --sid <sid> --app-pid <pid>");
        Console.Error.WriteLine("CleanAnalog.Tracer pending-add|pending-remove --list <file.json>");
        return 2;
    }

    static bool IsElevated()
    {
        using var id = WindowsIdentity.GetCurrent();
        return new WindowsPrincipal(id).IsInRole(WindowsBuiltInRole.Administrator);
    }

    static Dictionary<string, string> Options(string[] a)
    {
        var d = new Dictionary<string, string>(StringComparer.Ordinal);
        for (int i = 0; i + 1 < a.Length; i += 2)
        {
            if (!a[i].StartsWith("--", StringComparison.Ordinal) || d.ContainsKey(a[i])) throw new ArgumentException("Bad option " + a[i]);
            d[a[i]] = a[i + 1];
        }
        if (a.Length % 2 != 0) throw new ArgumentException("Missing value for " + a[^1]);
        return d;
    }

    public static string Need(Dictionary<string, string> o, string key) =>
        o.TryGetValue(key, out var v) && v.Length > 0 ? v : throw new ArgumentException("Missing " + key);

    /// <summary>A file in some user's CleanAnalog data folder (the helper may run as another administrator).</summary>
    public static string DataFile(string path, string extension)
    {
        if (!Path.IsPathFullyQualified(path) || path.StartsWith(@"\\", StringComparison.Ordinal) || path.Contains("..", StringComparison.Ordinal)
            || !path.EndsWith(extension, StringComparison.OrdinalIgnoreCase) || path.IndexOfAny(['"', '*', '?', '<', '>', '|']) >= 0 || path.IndexOf(':', 2) >= 0)
            throw new ArgumentException("Bad file");
        var full = Path.GetFullPath(path);
        if (!full.Contains(@"\CleanAnalog\", StringComparison.OrdinalIgnoreCase)) throw new ArgumentException("Outside CleanAnalog's data folder");
        if (!Directory.Exists(Path.GetDirectoryName(full))) throw new ArgumentException("No such folder");
        return full;
    }
}

/// <summary>
/// Install Tracker v2. Watches process start and stop, file creation, replacement, renaming and
/// deletion, and registry key and value changes, then writes them as JSON lines. It writes
/// process events for every process, and file and registry events only for processes that
/// started after tracing began and for Windows Installer (msiexec.exe); CleanAnalog decides
/// later which of those belong to the setup. It stops when the stop event is set, when the
/// setup's processes have all ended plus a grace period, when CleanAnalog exits, or after 4 hours.
/// </summary>
static unsafe class TraceCommand
{
    const long GraceMs = 15_000;
    const long MaxLines = 3_000_000;
    static readonly TimeSpan MaxDuration = TimeSpan.FromHours(4);
    static readonly TimeSpan RootTimeout = TimeSpan.FromMinutes(30);

    static readonly object Gate = new();
    static StreamWriter _out = null!;
    static DevicePathMap _devices = null!;
    static string _sid = "";
    static long _startFileTime;
    static long _lines;
    static bool _full;
    static ProcessTree _tree = null!;
    static HashSet<int> _before = [];
    static HashSet<int> _beforeInstaller = [];
    static readonly Dictionary<ulong, string> KeyNames = [];
    static readonly HashSet<string> Created = new(StringComparer.OrdinalIgnoreCase);
    static readonly List<(TraceEvent Event, long Due)> Renames = [];
    static int _self;

    public static int Run(Dictionary<string, string> o)
    {
        if (Layout.Check() is { } bad) { Console.Error.WriteLine(bad); return 3; }
        var outFile = Program.DataFile(Program.Need(o, "--out"), ".jsonl");
        var stopName = HelperArgs.CheckEventName(Program.Need(o, "--stop"));
        _sid = HelperArgs.CheckSid(Program.Need(o, "--sid"));
        var appPid = HelperArgs.CheckPid(int.Parse(Program.Need(o, "--app-pid"), System.Globalization.CultureInfo.InvariantCulture));
        var rootFile = outFile + ".root";
        _self = Environment.ProcessId;

        using var stop = EventWaitHandle.OpenExisting(@"Local\" + stopName);
        Process? app = null;
        try { app = Process.GetProcessById(appPid); } catch { return 2; }

        _devices = new DevicePathMap(QueryDevices());
        _tree = new ProcessTree(GraceMs);
        _startFileTime = DateTime.UtcNow.ToFileTimeUtc();
        var started = Stopwatch.StartNew();
        _out = new StreamWriter(new FileStream(outFile, FileMode.CreateNew, FileAccess.Write, FileShare.Read | FileShare.Delete), new System.Text.UTF8Encoding(false));

        // What was already running: their changes are ignored, except Windows Installer's.
        foreach (var p in Process.GetProcesses())
        {
            try
            {
                var image = p.ProcessName + ".exe";
                _tree.Running(p.Id, image);
                _before.Add(p.Id);
                if (_tree.FamilyOf(p.Id) == ProcessFamily.Installer) _beforeInstaller.Add(p.Id);
                Write(new TraceEvent { Op = TraceOps.Running, Pid = p.Id, Image = image });
            }
            catch { }
            finally { p.Dispose(); }
        }

        EtwSession? session = null;
        var callback = new EventRecordCallback(OnEvent);
        try
        {
            session = EtwSession.Start(callback);
            lock (Gate) { Write(new TraceEvent { Op = TraceOps.Ready, Time = Now() }); _out.Flush(); }

            int? root = null;
            while (true)
            {
                if (stop.WaitOne(100)) break;
                if (app.HasExited) break;
                if (started.Elapsed > MaxDuration) break;
                lock (Gate)
                {
                    if (root == null && File.Exists(rootFile) && int.TryParse(SafeRead(rootFile), out var r) && r > 4)
                    {
                        root = r;
                        _tree.SetRoot(r, Now());
                        Write(new TraceEvent { Op = TraceOps.Root, Pid = r, Time = Now() });
                    }
                    ResolveRenames(force: false);
                    _out.Flush();
                    if (root != null && _tree.Finished(Now())) break;
                }
                if (root == null && started.Elapsed > RootTimeout) break;
            }
        }
        finally
        {
            session?.Stop();
            lock (Gate)
            {
                ResolveRenames(force: true);
                Write(new TraceEvent { Op = TraceOps.End, Time = Now(), Lost = (session?.Lost ?? 0) + (_full ? 1 : 0) });
                _out.Flush();
                _out.Dispose();
            }
            session?.Dispose();
            GC.KeepAlive(callback);
            app.Dispose();
        }
        return 0;
    }

    static string SafeRead(string f) { try { return File.ReadAllText(f).Trim(); } catch { return ""; } }

    static long Now() => (DateTime.UtcNow.ToFileTimeUtc() - _startFileTime) / 10_000;

    static void Write(TraceEvent e)
    {
        bool process = e.Op is TraceOps.Start or TraceOps.Stop or TraceOps.Running or TraceOps.Root or TraceOps.Ready or TraceOps.End;
        if (!process && _lines >= MaxLines) { _full = true; return; }
        _out.WriteLine(TraceLog.Line(e));
        _lines++;
    }

    static Dictionary<string, string> QueryDevices()
    {
        var map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        var buf = stackalloc char[1024];
        for (char c = 'A'; c <= 'Z'; c++)
        {
            var drive = c + ":";
            var n = Native.QueryDosDeviceW(drive, buf, 1024);
            if (n == 0) continue;
            var target = new string(buf);
            if (target.Length > 0) map[drive] = target;
        }
        return map;
    }

    /// <summary>Events of processes that were running before tracing are ignored, except Windows Installer's.</summary>
    static bool Candidate(int pid) => pid != _self && pid > 4 && (!_before.Contains(pid) || _beforeInstaller.Contains(pid));

    static void OnEvent(EVENT_RECORD* e)
    {
        try
        {
            var h = e->EventHeader;
            long t = (h.TimeStamp - _startFileTime) / 10_000;
            if (h.ProviderId == EtwSession.ProcessProvider)
            {
                if (h.Id == 1)
                {
                    var pid = (int)(Tdh.Num(e, "ProcessID") ?? 0);
                    var ppid = (int)(Tdh.Num(e, "ParentProcessID") ?? 0);
                    var nt = Tdh.Str(e, "ImageName");
                    var image = _devices.ToDos(nt) ?? Path.GetFileName(nt ?? "");
                    lock (Gate)
                    {
                        _before.Remove(pid);
                        _beforeInstaller.Remove(pid);
                        _tree.Start(pid, ppid, image, t);
                        Write(new TraceEvent { Op = TraceOps.Start, Time = t, Pid = pid, ParentPid = ppid, Image = image });
                    }
                }
                else if (h.Id == 2)
                {
                    var pid = (int)(Tdh.Num(e, "ProcessID") ?? 0);
                    lock (Gate)
                    {
                        _tree.Stop(pid, t);
                        Write(new TraceEvent { Op = TraceOps.Stop, Time = t, Pid = pid });
                    }
                }
                return;
            }
            int who = (int)h.ProcessId;
            bool candidate;
            lock (Gate) candidate = Candidate(who);
            if (!candidate) return;
            TraceEvent? ev = h.ProviderId == EtwSession.FileProvider ? FileEvent(e, h.Id, who, t)
                : h.ProviderId == EtwSession.RegistryProvider ? RegistryEvent(e, h.Id, who, t) : null;
            if (ev == null) return;
            lock (Gate)
            {
                if (ev.Op == TraceOps.FileCreate && ev.Path != null) Created.Add(ev.Path);
                if (ev.Op == TraceOps.FileRename && ev.NewPath == null && ev.Path != null && Created.Contains(ev.Path))
                {
                    // The new name is not in the event: look for it shortly after (see ResolveRenames).
                    Renames.Add((ev, Environment.TickCount64 + 300));
                    return;
                }
                Write(ev);
            }
        }
        catch { /* never let an exception reach the ETW thread */ }
    }

    static TraceEvent? FileEvent(EVENT_RECORD* e, ushort id, int pid, long t)
    {
        switch (id)
        {
            case 30: // CreateNewFile: a file or folder that did not exist was created.
            {
                var path = _devices.ToDos(Tdh.Str(e, "FileName"));
                if (path == null) return null;
                var options = Tdh.Num(e, "CreateOptions") ?? 0;
                return new TraceEvent { Op = TraceOps.FileCreate, Time = t, Pid = pid, Path = path, IsDirectory = (options & 0x1) != 0 };
            }
            case 12: // Create: only opens that replace an existing file (supersede, overwrite, overwrite-if).
            {
                var options = Tdh.Num(e, "CreateOptions") ?? 0;
                var disposition = (options >> 24) & 0xFF;
                if ((options & 0x1) != 0 || disposition is not (0 or 4 or 5)) return null;
                var path = _devices.ToDos(Tdh.Str(e, "FileName"));
                return path == null ? null : new TraceEvent { Op = TraceOps.FileOverwrite, Time = t, Pid = pid, Path = path };
            }
            case 26: // DeletePath
            {
                var path = _devices.ToDos(Tdh.Str(e, "FilePath"));
                return path == null ? null : new TraceEvent { Op = TraceOps.FileDelete, Time = t, Pid = pid, Path = path };
            }
            case 27: // RenamePath: the file being renamed; its new name is not part of the event.
            {
                var path = _devices.ToDos(Tdh.Str(e, "FilePath"));
                return path == null ? null : new TraceEvent { Op = TraceOps.FileRename, Time = t, Pid = pid, Path = path };
            }
        }
        return null;
    }

    static TraceEvent? RegistryEvent(EVENT_RECORD* e, ushort id, int pid, long t)
    {
        switch (id)
        {
            case 1: // CreateKey
            case 2: // OpenKey
            {
                if ((Tdh.Num(e, "Status") ?? 1) != 0) return null;
                var name = NtRegistryPath.Combine(Tdh.Str(e, "BaseName"), Tdh.Str(e, "RelativeName"));
                var obj = Tdh.Num(e, "KeyObject") ?? 0;
                lock (Gate)
                {
                    if (KeyNames.Count > 200_000) KeyNames.Clear();
                    if (obj != 0 && name.StartsWith(@"\REGISTRY\", StringComparison.OrdinalIgnoreCase)) KeyNames[obj] = name;
                }
                if (id != 1 || (Tdh.Num(e, "Disposition") ?? 0) != 1) return null; // 1 = REG_CREATED_NEW_KEY
                var key = NtRegistryPath.ToDisplay(name, _sid);
                return key == null ? null : new TraceEvent { Op = TraceOps.KeyCreate, Time = t, Pid = pid, Key = key };
            }
            case 3: // DeleteKey
            {
                if ((Tdh.Num(e, "Status") ?? 1) != 0) return null;
                var key = NtRegistryPath.ToDisplay(KeyName(e), _sid);
                return key == null ? null : new TraceEvent { Op = TraceOps.KeyDelete, Time = t, Pid = pid, Key = key };
            }
            case 5: // SetValueKey
            {
                if ((Tdh.Num(e, "Status") ?? 1) != 0) return null;
                var key = NtRegistryPath.ToDisplay(KeyName(e), _sid);
                if (key == null) return null;
                var prevType = Tdh.Num(e, "PreviousDataType");
                var prevSize = Tdh.Num(e, "PreviousDataSize");
                bool? existed = prevType == null || prevSize == null ? null : !(prevType == 0 && prevSize == 0);
                return new TraceEvent
                {
                    Op = TraceOps.ValueSet, Time = t, Pid = pid, Key = key, Value = Tdh.Str(e, "ValueName") ?? "",
                    ValueType = (int?)Tdh.Num(e, "Type"), Existed = existed,
                };
            }
            case 6: // DeleteValueKey
            {
                if ((Tdh.Num(e, "Status") ?? 1) != 0) return null;
                var key = NtRegistryPath.ToDisplay(KeyName(e), _sid);
                return key == null ? null : new TraceEvent { Op = TraceOps.ValueDelete, Time = t, Pid = pid, Key = key, Value = Tdh.Str(e, "ValueName") ?? "" };
            }
        }
        return null;
    }

    /// <summary>The full key name: the event's own when it is absolute, else the name the key was opened with.</summary>
    static string? KeyName(EVENT_RECORD* e)
    {
        var name = Tdh.Str(e, "KeyName");
        if (name != null && name.StartsWith(@"\REGISTRY\", StringComparison.OrdinalIgnoreCase)) return name;
        var obj = Tdh.Num(e, "KeyObject") ?? 0;
        lock (Gate) return obj != 0 && KeyNames.TryGetValue(obj, out var n) ? n : null;
    }

    /// <summary>
    /// A file or folder created during the trace was renamed. Its new name is the one new entry
    /// in the same folder that was created after tracing began and is not known yet. When that is
    /// not clear, the new name stays unknown.
    /// </summary>
    static void ResolveRenames(bool force)
    {
        if (Renames.Count == 0) return;
        var now = Environment.TickCount64;
        var start = DateTime.FromFileTimeUtc(_startFileTime);
        foreach (var r in Renames.Where(r => force || now >= r.Due).ToList())
        {
            Renames.Remove(r);
            var from = r.Event.Path!;
            string? to = null;
            try
            {
                var dir = Path.GetDirectoryName(from);
                if (dir != null && Directory.Exists(dir) && !System.IO.File.Exists(from) && !Directory.Exists(from))
                {
                    var fresh = new DirectoryInfo(dir).EnumerateFileSystemInfos().Take(5000)
                        .Where(i => i.CreationTimeUtc >= start && !Created.Contains(i.FullName)).Select(i => i.FullName).ToList();
                    if (fresh.Count == 1) to = fresh[0];
                }
            }
            catch { }
            if (to != null) { Created.Remove(from); Created.Add(to); }
            Write(r.Event with { NewPath = to });
        }
    }
}

/// <summary>Deletion at restart: schedules and cancels the entries of a list CleanAnalog wrote.</summary>
static class PendingCommand
{
    static List<string> Entries(Dictionary<string, string> o)
    {
        var file = Program.DataFile(Program.Need(o, "--list"), ".json");
        var list = RebootList.Load(file) ?? throw new ArgumentException("Bad list");
        var windows = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
        foreach (var p in list.Entries)
            if (RebootList.CheckEntry(p, windows) is { } why) throw new ArgumentException($"{p}: {why}");
        if (list.Entries.Count is 0 or > RebootDeletePlanner.MaxEntries) throw new ArgumentException("Bad number of entries");
        return list.Entries;
    }

    /// <summary>MoveFileEx(path, NULL, MOVEFILE_DELAY_UNTIL_REBOOT): Windows deletes it early in the next start.</summary>
    public static int Add(Dictionary<string, string> o)
    {
        var entries = Entries(o);
        int failed = 0;
        foreach (var p in entries)
        {
            if (!System.IO.File.Exists(p) && !Directory.Exists(p)) { failed++; continue; }
            if (!Native.MoveFileExW(p, null, Native.MOVEFILE_DELAY_UNTIL_REBOOT)) failed++;
        }
        return failed == 0 ? 0 : 5;
    }

    /// <summary>Takes only those delete entries out of PendingFileRenameOperations; everything else stays.</summary>
    public static int Remove(Dictionary<string, string> o)
    {
        var entries = Entries(o);
        using var hklm = Microsoft.Win32.RegistryKey.OpenBaseKey(Microsoft.Win32.RegistryHive.LocalMachine, Microsoft.Win32.RegistryView.Registry64);
        using var key = hklm.OpenSubKey(PendingRenameOps.KeyPath, writable: true) ?? throw new InvalidOperationException("No Session Manager key");
        var current = key.GetValue(PendingRenameOps.ValueName, null, Microsoft.Win32.RegistryValueOptions.DoNotExpandEnvironmentNames) as string[];
        if (current == null) return 0;
        var (result, removed) = PendingRenameOps.RemoveDeletes(current, entries);
        if (removed == 0) return 0;
        if (result.Length == 0) key.DeleteValue(PendingRenameOps.ValueName, false);
        else key.SetValue(PendingRenameOps.ValueName, result, Microsoft.Win32.RegistryValueKind.MultiString);
        return 0;
    }
}
