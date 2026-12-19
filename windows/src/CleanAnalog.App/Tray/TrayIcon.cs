using System.Windows;
using CleanAnalog.App.Background;
using CleanAnalog.App.Modules.Overview;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Health;
using CleanAnalog.Core.Localization;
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
    WinForms.ContextMenuStrip? _menu;
    TrayPopup? _popup;
    DateTime _popupHiddenAt;

    TrayIcon()
    {
        L.Changed += () => Ui.Post(() => { Relabel(); UpdateTooltip(); });
    }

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
            // The English text is the key; the shown text follows the language (see Relabel).
            menu.Items.Add("Open CleanAnalog", null, (_, _) => App.Instance.ShowMainWindow());
            menu.Items.Add("Smart Scan", null, (_, _) => _ = SmartScanService.Shared.ScanAsync());
            menu.Items.Add("Run safe actions", null, (_, _) => _ = SmartScanService.Shared.RunSafeActionsAsync());
            menu.Items.Add(new WinForms.ToolStripSeparator());
            menu.Items.Add("Settings", null, (_, _) => App.Instance.ShowMainWindow("settings"));
            menu.Items.Add("Quit CleanAnalog", null, (_, _) => Application.Current.Shutdown());
            foreach (WinForms.ToolStripItem item in menu.Items) item.Tag = item.Text;
            _menu = menu;
            Relabel();

            _icon = new WinForms.NotifyIcon
            {
                Icon = LoadIcon(),
                Text = "CleanAnalog",
                ContextMenuStrip = menu,
                Visible = true,
            };
            _icon.MouseClick += (_, e) => { if (e.Button == WinForms.MouseButtons.Left) TogglePopup(); };
            HealthMonitor.Shared.Updated += UpdateTooltip;
            Modules.Settings.AppIconManager.IconChanged += RefreshIcon;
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
        Modules.Settings.AppIconManager.IconChanged -= RefreshIcon;
        _popup?.Close();
        _popup = null;
        if (_icon != null) { _icon.Visible = false; _icon.Dispose(); _icon = null; }
    }

    /// <summary>The same drawing as the window icon: Settings > App icon, light or dark with the theme.</summary>
    static System.Drawing.Icon LoadIcon()
    {
        var size = WinForms.SystemInformation.SmallIconSize;
        try
        {
            var res = Application.GetResourceStream(Modules.Settings.AppIconManager.CurrentIconUri);
            if (res != null) { using var cs = res.Stream; return new System.Drawing.Icon(cs, size); }
        }
        catch { /* fall back to the built-in icon */ }
        var fallback = Application.GetResourceStream(new Uri("pack://application:,,,/Assets/AppIcon.ico"));
        using var s = fallback!.Stream;
        return new System.Drawing.Icon(s, size);
    }

    /// <summary>Swaps the tray drawing when App icon or light/dark changes.</summary>
    void RefreshIcon()
    {
        if (_icon == null) return;
        try
        {
            var old = _icon.Icon;
            _icon.Icon = LoadIcon();
            old?.Dispose();
        }
        catch (Exception ex) { System.Diagnostics.Debug.WriteLine(ex); }
    }

    void Relabel()
    {
        if (_menu == null) return;
        foreach (WinForms.ToolStripItem item in _menu.Items)
            if (item.Tag is string key) item.Text = L.T(key);
    }

    void UpdateTooltip()
    {
        if (_icon == null) return;
        var h = HealthMonitor.Shared;
        var text = L.F("CleanAnalog · Health {0} ({1})", h.Score.Value, h.Score.Grade.Label());
        if (h.Sample?.SystemDiskFree is { } free) text += "\n" + L.F("{0} free", Fmt.Bytes(free));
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
