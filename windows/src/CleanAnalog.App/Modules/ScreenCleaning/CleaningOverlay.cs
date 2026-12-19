using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Shapes;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.ScreenCleaning;
using CleanAnalog.Platform.ScreenCleaning;
using Microsoft.Win32;
using WinForms = System.Windows.Forms;

namespace CleanAnalog.App.Modules.ScreenCleaning;

/// <summary>
/// One cleaning session: a topmost black window on every screen, keyboard swallowed by an in-app
/// low-level hook (mouse too when asked). It always ends: by the timer (at most 5 minutes), by holding
/// Esc for 2 seconds, by Finish (when the mouse is free), or when the screens, power or session change.
/// Ctrl+Alt+Del is handled by Windows and always works.
/// </summary>
public sealed class CleaningOverlay
{
    // The screen must be black whatever the theme: these are the session's own colours, not UI colours.
    static readonly Brush Black = Brushes.Black;
    static readonly Brush Dim = new SolidColorBrush(Color.FromArgb(0x70, 0xFF, 0xFF, 0xFF));
    static readonly Brush Faint = new SolidColorBrush(Color.FromArgb(0x30, 0xFF, 0xFF, 0xFF));

    readonly ScreenCleaningSession _session;
    readonly bool _lockMouse;
    readonly List<Window> _windows = [];
    readonly List<(TextBlock Count, TextBlock Hint, Ellipse Ring)> _labels = [];
    readonly System.Windows.Threading.DispatcherTimer _timer = new() { Interval = TimeSpan.FromMilliseconds(100) };
    LowLevelInputBlocker? _blocker;
    readonly TaskCompletionSource<ScreenCleaningEndReason> _done = new();

    CleaningOverlay(ScreenCleaningDuration duration, bool lockMouse)
    {
        _session = new ScreenCleaningSession(DateTimeOffset.Now, (int)duration);
        _lockMouse = lockMouse;
    }

    /// <summary>Runs a session and returns why it ended.</summary>
    public static Task<ScreenCleaningEndReason> RunAsync(ScreenCleaningDuration duration, bool lockMouse)
    {
        var o = new CleaningOverlay(duration, lockMouse);
        try { o.Start(); }
        catch
        {
            // A failure after some black windows exist must not leave them up: their Closing is
            // cancelled until the session ends, so end it (input released, windows closed) first.
            o.Finish(ScreenCleaningEndReason.SystemEvent);
            throw;
        }
        return o._done.Task;
    }

    void Start()
    {
        foreach (var screen in WinForms.Screen.AllScreens) CreateWindow(screen);
        _blocker = new LowLevelInputBlocker();
        _blocker.Key += OnKey;
        if (!_blocker.Install(_lockMouse))
        {
            // Without the keyboard lock, typing would reach other programs: do not pretend.
            Finish(ScreenCleaningEndReason.InputLockLost);
            return;
        }
        SystemEvents.DisplaySettingsChanged += OnSystemEvent;
        SystemEvents.PowerModeChanged += OnPower;
        SystemEvents.SessionSwitch += OnSessionSwitch;
        App.Exiting += OnExiting;
        _timer.Tick += (_, _) => Tick();
        _timer.Start();
        Tick();
    }

    void CreateWindow(WinForms.Screen screen)
    {
        var count = new TextBlock { FontSize = 15, Foreground = Dim, HorizontalAlignment = HorizontalAlignment.Center };
        var hint = new TextBlock
        {
            FontSize = 13, Foreground = Faint, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 6, 0, 0),
            Text = _lockMouse ? L.T("Hold Esc for 2 seconds to stop.") : L.T("Hold Esc for 2 seconds or click Finish to stop."),
        };
        var ring = new Ellipse { Width = 10, Height = 10, Fill = Dim, Opacity = 0, Margin = new Thickness(0, 10, 0, 0), HorizontalAlignment = HorizontalAlignment.Center };
        var panel = new StackPanel { VerticalAlignment = VerticalAlignment.Bottom, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 0, 0, 48) };
        panel.Children.Add(count);
        panel.Children.Add(hint);
        panel.Children.Add(ring);
        if (!_lockMouse && screen.Primary)
        {
            var finish = new Button
            {
                Content = L.T("Finish"), Margin = new Thickness(0, 16, 0, 0), Padding = new Thickness(22, 6, 22, 6),
                HorizontalAlignment = HorizontalAlignment.Center, Foreground = Dim, Background = Brushes.Transparent, BorderBrush = Faint, Cursor = System.Windows.Input.Cursors.Hand,
            };
            finish.Click += (_, _) => Finish(ScreenCleaningEndReason.FinishButton);
            panel.Children.Add(finish);
        }
        _labels.Add((count, hint, ring));

        var w = new Window
        {
            WindowStyle = WindowStyle.None, ResizeMode = ResizeMode.NoResize, ShowInTaskbar = false, Topmost = true,
            Background = Black, Content = new Grid { Children = { panel } }, Title = L.T("Screen Cleaning"),
            Cursor = _lockMouse ? System.Windows.Input.Cursors.None : null,
            Left = 0, Top = 0, Width = 100, Height = 100, ShowActivated = true,
        };
        var b = screen.Bounds;
        w.SourceInitialized += (_, _) =>
        {
            var hwnd = new WindowInteropHelper(w).Handle;
            SetWindowPos(hwnd, HwndTopmost, b.X, b.Y, b.Width, b.Height, SwpShowWindow);
        };
        w.Closing += (_, e) => { if (!_session.IsFinished) e.Cancel = true; };
        // Listed before it is shown, so Finish closes it even if showing it fails.
        _windows.Add(w);
        w.Show();
        w.Activate();
    }

    void OnKey(int vk, bool down)
    {
        var now = DateTimeOffset.Now;
        if (down) _session.KeyDown(vk, now); else _session.KeyUp(vk, now);
    }

    void Tick()
    {
        var now = DateTimeOffset.Now;
        if (_session.Tick(now) is { } reason) { Finish(reason); return; }
        if (_blocker is { KeyboardLocked: false }) { Finish(ScreenCleaningEndReason.InputLockLost); return; }
        var text = ScreenCleaningSession.CountdownText(_session.Remaining(now));
        var hold = _session.ExitProgress(now);
        foreach (var (count, hint, ring) in _labels)
        {
            count.Text = text;
            ring.Opacity = hold > 0 ? 1 : 0;
            ring.Width = ring.Height = 10 + 30 * hold;
            if (hold > 0) hint.Text = L.T("Keep holding…");
            else hint.Text = _lockMouse ? L.T("Hold Esc for 2 seconds to stop.") : L.T("Hold Esc for 2 seconds or click Finish to stop.");
        }
        // Keep the overlay on top if another window pushed in front.
        if (_windows.Count > 0 && !_windows.Any(w => w.IsActive)) _windows[0].Activate();
    }

    void OnSystemEvent(object? s, EventArgs e) => Post(() => Finish(ScreenCleaningEndReason.SystemEvent));
    void OnPower(object? s, PowerModeChangedEventArgs e) { if (e.Mode == PowerModes.Suspend) Post(() => Finish(ScreenCleaningEndReason.SystemEvent)); }
    void OnSessionSwitch(object? s, SessionSwitchEventArgs e) => Post(() => Finish(ScreenCleaningEndReason.SystemEvent));
    void OnExiting() => Finish(ScreenCleaningEndReason.SystemEvent);
    static void Post(Action a) => Application.Current?.Dispatcher.BeginInvoke(a);

    void Finish(ScreenCleaningEndReason reason)
    {
        if (_done.Task.IsCompleted) return;
        _session.End(reason);
        _timer.Stop();
        // Release input first, whatever happens next.
        if (_blocker != null) { _blocker.Key -= OnKey; _blocker.Dispose(); _blocker = null; }
        SystemEvents.DisplaySettingsChanged -= OnSystemEvent;
        SystemEvents.PowerModeChanged -= OnPower;
        SystemEvents.SessionSwitch -= OnSessionSwitch;
        App.Exiting -= OnExiting;
        foreach (var w in _windows) { try { w.Close(); } catch { } }
        _windows.Clear();
        _done.TrySetResult(_session.EndReason ?? reason);
    }

    static readonly IntPtr HwndTopmost = new(-1);
    const uint SwpShowWindow = 0x0040;

    [DllImport("user32.dll", SetLastError = true)]
    static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int x, int y, int cx, int cy, uint flags);
}
