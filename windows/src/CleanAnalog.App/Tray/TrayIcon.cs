using System.Windows;
using CleanAnalog.App.Background;
using CleanAnalog.App.Modules.Overview;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Format;
using WinForms = System.Windows.Forms;

namespace CleanAnalog.App.Tray;

/// <summary>
/// The notification-area icon (spec 27). Left click opens the popup, right click a short menu.
/// Present while Settings > Show tray icon is on; closing the main window then keeps the app running.
/// </summary>
public sealed class TrayIcon : IDisposable
{
    public static TrayIcon Shared { get; } = new();

    WinForms.NotifyIcon? _icon;
    TrayPopup? _popup;
    DateTime _popupHiddenAt;

    static AppServices S => AppServices.Current;

    public bool IsVisible => _icon != null;

    /// <summary>Shows or removes the icon to match the setting.</summary>
    public void Apply()
    {
        if (S.Settings.ShowTrayIcon && _icon == null) Create();
        else if (!S.Settings.ShowTrayIcon && _icon != null) Remove();
        App.TrayPresent = _icon != null;
    }

    void Create()
    {
        try
        {
            var menu = new WinForms.ContextMenuStrip();
            menu.Items.Add("Open CleanAnalog", null, (_, _) => App.Instance.ShowMainWindow());
            menu.Items.Add("Smart Scan", null, (_, _) => _ = SmartScanService.Shared.ScanAsync());
            menu.Items.Add("Run safe actions", null, (_, _) => _ = SmartScanService.Shared.RunSafeActionsAsync());
            menu.Items.Add(new WinForms.ToolStripSeparator());
            menu.Items.Add("Settings", null, (_, _) => App.Instance.ShowMainWindow("settings"));
            menu.Items.Add("Quit CleanAnalog", null, (_, _) => Application.Current.Shutdown());

            _icon = new WinForms.NotifyIcon
            {
                Icon = LoadIcon(),
                Text = "CleanAnalog",
                ContextMenuStrip = menu,
                Visible = true,
            };
            _icon.MouseClick += (_, e) => { if (e.Button == WinForms.MouseButtons.Left) TogglePopup(); };
            HealthMonitor.Shared.Updated += UpdateTooltip;
            UpdateTooltip();
        }
        catch (Exception ex)
        {
            System.Diagnostics.Debug.WriteLine(ex);
            _icon = null;
        }
    }

    void Remove()
    {
        HealthMonitor.Shared.Updated -= UpdateTooltip;
        _popup?.Close();
        _popup = null;
        if (_icon != null) { _icon.Visible = false; _icon.Dispose(); _icon = null; }
    }

    static System.Drawing.Icon LoadIcon()
    {
        var res = Application.GetResourceStream(new Uri("pack://application:,,,/Assets/AppIcon.ico"));
        using var s = res!.Stream;
        var size = WinForms.SystemInformation.SmallIconSize;
        return new System.Drawing.Icon(s, size);
    }

    void UpdateTooltip()
    {
        if (_icon == null) return;
        var h = HealthMonitor.Shared;
        var text = $"CleanAnalog · Health {h.Score.Value} ({h.Score.Grade})";
        if (h.Sample?.SystemDiskFree is { } free) text += $"\n{Fmt.Bytes(free)} free";
        _icon.Text = text.Length > 120 ? text[..120] : text;
    }

    public void TogglePopup()
    {
        if (_popup is { IsVisible: true }) { _popup.Hide(); return; }
        // A click on the icon first deactivates (hides) the popup; do not reopen it on that same click.
        if ((DateTime.Now - _popupHiddenAt).TotalMilliseconds < 300) return;
        ShowPopup();
    }

    public void ShowPopup()
    {
        if (_popup == null)
        {
            _popup = new TrayPopup();
            _popup.Hidden += () => _popupHiddenAt = DateTime.Now;
        }
        _popup.ShowNearTray();
    }

    public void Dispose() => Remove();
}

/// <summary>Creates the tray icon at startup (not for --scheduled-cleanup runs) and follows the setting.</summary>
public sealed class TrayStartupHook : IStartupHook
{
    public int Order => 20;

    public void OnStartup(StartupEventArgs e)
    {
        if (e.Args.Contains("--scheduled-cleanup")) return;
        TrayIcon.Shared.Apply();
        AppServices.Current.SettingsChanged += TrayIcon.Shared.Apply;
        App.Exiting += TrayIcon.Shared.Dispose;
        // Started in the background but the icon could not be created: show the window so the app is reachable.
        if (e.Args.Contains("--background") && !TrayIcon.Shared.IsVisible)
            Application.Current.Dispatcher.BeginInvoke(() => App.Instance.ShowMainWindow());
        if (e.Args.Contains("--tray-popup"))
            Application.Current.Dispatcher.BeginInvoke(() => TrayIcon.Shared.ShowPopup(), System.Windows.Threading.DispatcherPriority.ApplicationIdle);
    }
}
