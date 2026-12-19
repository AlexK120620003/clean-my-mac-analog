using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Security.Principal;
using CleanAnalog.Core.Apps;
using CleanAnalog.Core.Services;

namespace CleanAnalog.Platform.Apps;

/// <summary>
/// Install Tracker v2 on the real PC: starts CleanAnalog.Tracer.exe with one UAC prompt and
/// talks to it through files in CleanAnalog's data folder and a named stop event. Only called
/// after the user chose a setup and confirmed.
/// </summary>
public sealed class EtwInstallTracer(IElevatedRunner elevated, string tracerExe) : IInstallTracer
{
    public async Task<TracerStart> StartAsync(string outputFile, CancellationToken ct = default)
    {
        if (!File.Exists(tracerExe)) return new TracerStart(null, false, "The tracer helper is missing next to CleanAnalog.exe.");
        var name = HelperArgs.EventPrefix + Guid.NewGuid().ToString("N");
        var stop = new EventWaitHandle(false, EventResetMode.ManualReset, @"Local\" + name);
        PrivilegedCommand cmd;
        try
        {
            using var id = WindowsIdentity.GetCurrent();
            cmd = PrivilegedCommand.StartInstallTracer(tracerExe, outputFile, name, id.User?.Value ?? "", Environment.ProcessId);
        }
        catch (ArgumentException ex) { stop.Dispose(); return new TracerStart(null, false, ex.Message); }
        Directory.CreateDirectory(Path.GetDirectoryName(outputFile)!);
        var run = elevated.RunAsync(cmd, CancellationToken.None);
        var deadline = DateTime.UtcNow + TimeSpan.FromMinutes(3);
        while (true)
        {
            if (TraceLog.IsReady(outputFile)) return new TracerStart(new EtwTraceSession(outputFile, stop, run), false, null);
            if (run.IsCompleted)
            {
                var r = await run;
                stop.Dispose();
                if (r.ExitCode == 1223) return new TracerStart(null, true, "The administrator prompt was cancelled");
                return new TracerStart(null, false, r.ExitCode switch
                {
                    3 => "Event tracing is not available on this PC",
                    2 => "The tracer refused its arguments",
                    _ => $"The tracer stopped (exit code {r.ExitCode})",
                });
            }
            if (DateTime.UtcNow > deadline || ct.IsCancellationRequested)
            {
                stop.Set();
                stop.Dispose();
                return new TracerStart(null, false, "The tracer did not start in time");
            }
            await Task.Delay(200, CancellationToken.None);
        }
    }

    sealed class EtwTraceSession(string file, EventWaitHandle stop, Task<CommandResult> run) : ITraceSession
    {
        bool _disposed;

        public void SetRoot(int pid) => File.WriteAllText(file + ".root", pid.ToString(CultureInfo.InvariantCulture));

        public bool Stopped => run.IsCompleted;

        public async Task StopAsync(TimeSpan timeout)
        {
            if (!_disposed) stop.Set();
            await Task.WhenAny(run, Task.Delay(timeout));
        }

        public IReadOnlyList<TraceEvent> ReadEvents() => TraceLog.Read(file);

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            try { stop.Set(); } catch { }
            stop.Dispose();
            foreach (var f in new[] { file, file + ".root" })
                try { if (File.Exists(f)) File.Delete(f); } catch { }
        }
    }
}

/// <summary>Starts a setup through the shell (it may ask for administrator rights itself) and returns its process id.</summary>
public sealed class WindowsTrackedLauncher : ITrackedLauncher
{
    public (int? Pid, Task<int?> Exited, string? Error) Start(CommandParts command)
    {
        try
        {
            var p = Process.Start(new ProcessStartInfo(command.FileName, command.Arguments) { UseShellExecute = true });
            if (p == null) return (null, Task.FromResult<int?>(null), "The setup did not start.");
            var pid = p.Id;
            var exited = Task.Run(async () =>
            {
                using (p)
                {
                    await p.WaitForExitAsync();
                    try { return (int?)p.ExitCode; } catch { return null; }
                }
            });
            return (pid, exited, null);
        }
        catch (Win32Exception ex) when (ex.NativeErrorCode == 1223)
        {
            return (null, Task.FromResult<int?>(null), "The administrator prompt was cancelled.");
        }
        catch (Exception ex) { return (null, Task.FromResult<int?>(null), ex.Message); }
    }
}

/// <summary>
/// Real processes, read with the least access (PROCESS_QUERY_LIMITED_INFORMATION). Closing asks
/// the main window to close; ending uses TerminateProcess and only ever runs on a process the
/// user agreed to end, checked again just before.
/// </summary>
public sealed class WindowsProcessControl : IProcessControl
{
    const uint PROCESS_QUERY_LIMITED_INFORMATION = 0x1000;

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern IntPtr OpenProcess(uint access, bool inherit, int pid);

    [DllImport("kernel32.dll")]
    static extern bool CloseHandle(IntPtr h);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool QueryFullProcessImageNameW(IntPtr h, uint flags, char[] name, ref uint size);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool IsProcessCritical(IntPtr h, out bool critical);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetProcessTimes(IntPtr h, out long creation, out long exit, out long kernel, out long user);

    public int CurrentSessionId { get; } = Process.GetCurrentProcess().SessionId;
    public int CurrentProcessId => Environment.ProcessId;

    public IReadOnlyList<RunningProcess> List()
    {
        var list = new List<RunningProcess>();
        foreach (var p in Process.GetProcesses())
        {
            try { if (Describe(p) is { } r) list.Add(r); }
            catch { }
            finally { p.Dispose(); }
        }
        return list;
    }

    static RunningProcess? Describe(Process p)
    {
        string? image = null;
        bool critical = false;
        DateTimeOffset? started = null;
        var h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, p.Id);
        if (h != IntPtr.Zero)
        {
            try
            {
                var buf = new char[32_768];
                uint size = (uint)buf.Length;
                if (QueryFullProcessImageNameW(h, 0, buf, ref size)) image = new string(buf, 0, (int)size);
                if (IsProcessCritical(h, out var c)) critical = c;
                if (GetProcessTimes(h, out var creation, out _, out _, out _) && creation > 0) started = DateTimeOffset.FromFileTime(creation);
            }
            finally { CloseHandle(h); }
        }
        IntPtr window = IntPtr.Zero;
        string? title = null;
        try { window = p.MainWindowHandle; title = p.MainWindowTitle; } catch { }
        int session = -1;
        try { session = p.SessionId; } catch { }
        return new RunningProcess
        {
            Pid = p.Id,
            Name = (image != null ? Path.GetFileName(image) : p.ProcessName + ".exe"),
            ImagePath = image,
            SessionId = session,
            IsCritical = critical,
            HasWindow = window != IntPtr.Zero,
            WindowTitle = string.IsNullOrWhiteSpace(title) ? null : title,
            Started = started,
        };
    }

    public RunningProcess? Find(int pid)
    {
        try
        {
            using var p = Process.GetProcessById(pid);
            return p.HasExited ? null : Describe(p);
        }
        catch { return null; }
    }

    public bool RequestClose(int pid)
    {
        try
        {
            using var p = Process.GetProcessById(pid);
            return p.CloseMainWindow();
        }
        catch { return false; }
    }

    public string? Kill(int pid)
    {
        try
        {
            using var p = Process.GetProcessById(pid);
            p.Kill();
            p.WaitForExit(5000);
            return null;
        }
        catch (Win32Exception ex) when (ex.NativeErrorCode == 5) { return "Needs administrator rights"; }
        catch (ArgumentException) { return null; } // already gone
        catch (Exception ex) { return ex.Message; }
    }
}

/// <summary>Read-only: is a file (or a file inside a folder) open in another program right now?</summary>
public static class WindowsLockProbe
{
    const int MaxFiles = 3000;

    public static bool InUse(string path)
    {
        if (File.Exists(path)) return Locked(path);
        if (!Directory.Exists(path)) return false;
        int n = 0;
        try
        {
            foreach (var f in Directory.EnumerateFiles(path, "*", new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true, AttributesToSkip = FileAttributes.ReparsePoint }))
            {
                if (++n > MaxFiles) return false;
                if (Locked(f)) return true;
            }
        }
        catch { }
        return false;
    }

    static bool Locked(string file)
    {
        try
        {
            using var fs = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.None);
            return false;
        }
        catch (IOException ex) { return (ex.HResult & 0xFFFF) is 32 or 33; }
        catch { return false; }
    }
}
