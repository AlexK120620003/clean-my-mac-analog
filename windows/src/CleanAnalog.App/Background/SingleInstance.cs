using System.IO;
using System.IO.Pipes;
using System.Windows;
using CleanAnalog.App.Services;

namespace CleanAnalog.App.Background;

/// <summary>
/// One CleanAnalog per user session. With the tray icon on and launch at sign-in, a second start
/// (Start menu, notification click) hands its "--open &lt;module&gt;" to the running copy, which shows its
/// window, and exits. --demo sessions and --scheduled-cleanup runs stay separate on purpose.
/// </summary>
public sealed class SingleInstanceHook : IStartupHook
{
    public int Order => -100;

    static Mutex? _mutex;
    // Stable across processes (string.GetHashCode is not): user SID + session.
    static readonly string Name = "CleanAnalog-" + (System.Security.Principal.WindowsIdentity.GetCurrent().User?.Value ?? Environment.UserName)
        + "-" + System.Diagnostics.Process.GetCurrentProcess().SessionId;

    public void OnStartup(StartupEventArgs e)
    {
        if (AppServices.Current.SessionOnly || e.Args.Contains("--scheduled-cleanup")) return;
        _mutex = new Mutex(initiallyOwned: true, @"Local\" + Name, out var first);
        if (first)
        {
            App.Exiting += () => { try { _mutex?.ReleaseMutex(); } catch { } };
            _ = Task.Run(ServeAsync);
            return;
        }
        // Another copy runs: pass the request on and leave before any window or tray icon appears.
        try
        {
            using var client = new NamedPipeClientStream(".", Name, PipeDirection.Out);
            client.Connect(2000);
            using var w = new StreamWriter(client) { AutoFlush = true };
            var i = Array.IndexOf(e.Args, "--open");
            w.WriteLine(i >= 0 && i + 1 < e.Args.Length ? e.Args[i + 1] : e.Args.Contains("--background") ? "--background" : "");
        }
        catch { /* the other copy is not answering: start normally */ return; }
        Environment.Exit(0);
    }

    static async Task ServeAsync()
    {
        while (true)
        {
            try
            {
                using var server = new NamedPipeServerStream(Name, PipeDirection.In, 1, PipeTransmissionMode.Byte, PipeOptions.Asynchronous);
                await server.WaitForConnectionAsync();
                using var r = new StreamReader(server);
                var line = (await r.ReadLineAsync())?.Trim() ?? "";
                if (line == "--background") continue;   // a sign-in start while already running: nothing to do
                var module = line.Length > 0 && Shell.ModuleRegistry.All.Any(m => m.Id == line) ? line : null;
                Application.Current?.Dispatcher.BeginInvoke(() => App.Instance.ShowMainWindow(module));
            }
            catch { await Task.Delay(1000); }
        }
    }
}
