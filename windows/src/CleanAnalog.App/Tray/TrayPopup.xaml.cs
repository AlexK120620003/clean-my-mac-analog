using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using CleanAnalog.App.Background;
using CleanAnalog.App.Theme;
using WinForms = System.Windows.Forms;

namespace CleanAnalog.App.Tray;

/// <summary>The window that opens from the tray icon, placed next to the taskbar like the Windows flyouts.</summary>
public partial class TrayPopup : Window
{
    readonly DispatcherTimer _refresh = new() { Interval = TimeSpan.FromSeconds(3) };
    readonly TrayViewModel _vm = new();

    public event Action? Hidden;

    public TrayPopup()
    {
        InitializeComponent();
        DataContext = _vm;
        _refresh.Tick += (_, _) => HealthMonitor.Shared.Refresh();
        Deactivated += (_, _) => Hide();
        IsVisibleChanged += (_, e) =>
        {
            if (e.NewValue is true) { _refresh.Start(); HealthMonitor.Shared.Refresh(); _vm.Refresh(); }
            else { _refresh.Stop(); Hidden?.Invoke(); }
        };
        PreviewKeyDown += (_, e) => { if (e.Key == Key.Escape) Hide(); };
        // Opening the main window from a link deactivates the popup, which hides it.
        SourceInitialized += (_, _) => ThemeManager.ApplyTitleBar(this);
    }

    /// <summary>Shows the popup in the corner of the work area next to the taskbar of the screen under the pointer.</summary>
    public void ShowNearTray()
    {
        Opacity = 0;
        Show();
        UpdateLayout();
        var screen = WinForms.Screen.FromPoint(WinForms.Cursor.Position);
        var dpi = VisualTreeHelper.GetDpi(this);
        Rect Dip(System.Drawing.Rectangle r) => new(r.X / dpi.DpiScaleX, r.Y / dpi.DpiScaleY, r.Width / dpi.DpiScaleX, r.Height / dpi.DpiScaleY);
        var work = Dip(screen.WorkingArea);
        var bounds = Dip(screen.Bounds);
        var w = ActualWidth;
        var h = Math.Min(ActualHeight, work.Height);
        // Taskbar at the top or on the left: open there; otherwise bottom right.
        Left = work.Left > bounds.Left ? work.Left + 4 : work.Right - w - 4;
        Top = work.Top > bounds.Top ? work.Top + 4 : work.Bottom - h - 4;
        Opacity = 1;
        Activate();
    }
}
