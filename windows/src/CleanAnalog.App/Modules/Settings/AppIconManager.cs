using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using CleanAnalog.App.Services;
using CleanAnalog.App.Theme;
using CleanAnalog.Core.Settings;

namespace CleanAnalog.App.Modules.Settings;

/// <summary>
/// Settings > General > App icon: sets the window and taskbar icon of every window (WM_SETICON via
/// Window.Icon) right away, in the light or dark drawing that matches the current theme.
/// </summary>
public sealed class AppIconManager : IStartupHook
{
    public int Order => -10;

    static bool _registered;

    public void OnStartup(StartupEventArgs e)
    {
        if (_registered) return;
        _registered = true;
        EventManager.RegisterClassHandler(typeof(Window), FrameworkElement.LoadedEvent, new RoutedEventHandler((s, _) =>
        {
            if (s is Window w) Apply(w);
        }));
        AppServices.Current.SettingsChanged += ApplyAll;
        ThemeManager.Changed += ApplyAll;
        ApplyAll();
    }

    public static string StyleKey(AppIconStyle style) => style.ToString().ToLowerInvariant();

    public static Uri IconUri(AppIconStyle style, bool dark, string ext) =>
        new($"pack://application:,,,/CleanAnalog;component/Assets/Icons/AppIcon-{StyleKey(style)}-{(dark ? "dark" : "light")}.{ext}");

    public static ImageSource? Preview(AppIconStyle style, bool dark)
    {
        try
        {
            var img = new BitmapImage();
            img.BeginInit();
            img.UriSource = IconUri(style, dark, "png");
            img.CacheOption = BitmapCacheOption.OnLoad;
            img.EndInit();
            img.Freeze();
            return img;
        }
        catch { return null; }
    }

    static AppIconStyle? _appliedStyle;
    static bool _appliedDark;
    static ImageSource? _icon;

    static ImageSource? Current()
    {
        var style = AppServices.Current.Settings.AppIcon;
        var dark = ThemeManager.IsDark;
        if (_icon != null && _appliedStyle == style && _appliedDark == dark) return _icon;
        try
        {
            var frame = BitmapFrame.Create(IconUri(style, dark, "ico"), BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
            _icon = frame;
            _appliedStyle = style;
            _appliedDark = dark;
        }
        catch { _icon = null; }
        return _icon;
    }

    static void Apply(Window w)
    {
        var icon = Current();
        if (icon != null && !ReferenceEquals(w.Icon, icon)) w.Icon = icon;
    }

    static void ApplyAll()
    {
        if (Application.Current == null) return;
        Application.Current.Dispatcher.BeginInvoke(() =>
        {
            foreach (Window w in Application.Current.Windows) Apply(w);
            RefreshLogo();
            var now = (AppServices.Current.Settings.AppIcon, ThemeManager.IsDark);
            if (_announced == now) return;
            _announced = now;
            IconChanged?.Invoke();
        });
    }

    // ----- In-app logo (sidebar header etc.) -----
    static AppIconStyle? _logoStyle;
    static bool _logoDark;
    static ImageSource? _logo;

    /// <summary>
    /// The chosen App icon drawing for the current theme, as a PNG for in-app logos. Bind with
    /// <c>{Binding Path=(set:AppIconManager.CurrentImage)}</c>; WPF follows <see cref="CurrentImageChanged"/>.
    /// </summary>
    public static ImageSource? CurrentImage
    {
        get
        {
            AppIconStyle style;
            try { style = AppServices.Current.Settings.AppIcon; } catch { style = AppIconStyle.Broom; }
            var dark = ThemeManager.IsDark;
            if (_logo == null || _logoStyle != style || _logoDark != dark)
            {
                _logo = Preview(style, dark);
                _logoStyle = style;
                _logoDark = dark;
            }
            return _logo;
        }
    }

    /// <summary>Raised when <see cref="CurrentImage"/> may have changed (style or theme).</summary>
    public static event EventHandler? CurrentImageChanged;

    static void RefreshLogo()
    {
        var before = _logo;
        if (!ReferenceEquals(before, CurrentImage)) CurrentImageChanged?.Invoke(null, EventArgs.Empty);
    }

    // ----- for icons outside WPF windows (the tray icon) -----
    static (AppIconStyle, bool)? _announced;

    /// <summary>Raised on the UI thread when the chosen icon or light/dark changes (after windows are updated).</summary>
    public static event Action? IconChanged;

    /// <summary>The .ico for the current App icon setting and theme (the one windows show).</summary>
    public static Uri CurrentIconUri => IconUri(AppServices.Current.Settings.AppIcon, ThemeManager.IsDark, "ico");
}
