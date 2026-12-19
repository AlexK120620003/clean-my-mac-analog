using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using CleanAnalog.Core.Settings;
using Microsoft.Win32;

namespace CleanAnalog.App.Theme;

/// <summary>Switches the Tide light/dark dictionaries live and keeps window title bars in step.</summary>
public static class ThemeManager
{
    static ResourceDictionary? _current;
    public static bool IsDark { get; private set; }
    public static event Action? Changed;

    public static void Initialize(Appearance appearance)
    {
        SystemEvents.UserPreferenceChanged += (_, e) =>
        {
            // Windows light/dark switch arrives as General (ImmersiveColorSet); Color covers accent/high-contrast changes.
            if (e.Category is UserPreferenceCategory.General or UserPreferenceCategory.Color && _appearance == Appearance.System)
                Application.Current.Dispatcher.Invoke(() => Apply(Appearance.System));
        };
        Apply(appearance);
    }

    static Appearance _appearance;

    public static void Apply(Appearance appearance)
    {
        var dark = appearance switch
        {
            Appearance.Dark => true,
            Appearance.Light => false,
            _ => SystemPrefersDark(),
        };
        _appearance = appearance;
        // Called on every settings change: swap the dictionaries only when light/dark really changes.
        if (_current != null && dark == IsDark) return;
        IsDark = dark;
        var dict = new ResourceDictionary
        {
            Source = new Uri($"pack://application:,,,/CleanAnalog;component/Theme/Colors.{(IsDark ? "Dark" : "Light")}.xaml"),
        };
        var merged = Application.Current.Resources.MergedDictionaries;
        if (_current != null) merged.Remove(_current);
        // First run: drop the Colors.Light.xaml that App.xaml merges statically, or it would override the new one.
        else foreach (var d in merged.Where(d => d.Source?.OriginalString.Contains("Colors.", StringComparison.Ordinal) == true).ToList()) merged.Remove(d);
        merged.Insert(0, dict);
        _current = dict;
        foreach (Window w in Application.Current.Windows) ApplyTitleBar(w);
        Changed?.Invoke();
    }

    public static bool SystemPrefersDark()
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
            return key?.GetValue("AppsUseLightTheme") is int v && v == 0;
        }
        catch { return false; }
    }

    [DllImport("dwmapi.dll")]
    static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);

    /// <summary>Dark title bar and a caption color that matches the sidebar (Windows 11).</summary>
    public static void ApplyTitleBar(Window w)
    {
        var hwnd = new WindowInteropHelper(w).Handle;
        if (hwnd == IntPtr.Zero) { w.SourceInitialized += (_, _) => ApplyTitleBar(w); return; }
        int dark = IsDark ? 1 : 0;
        DwmSetWindowAttribute(hwnd, 20, ref dark, sizeof(int)); // DWMWA_USE_IMMERSIVE_DARK_MODE
        if (Application.Current.TryFindResource("C.BgSidebar") is Color c)
        {
            int colorRef = c.R | (c.G << 8) | (c.B << 16);
            DwmSetWindowAttribute(hwnd, 35, ref colorRef, sizeof(int)); // DWMWA_CAPTION_COLOR
            if (Application.Current.TryFindResource("C.TextPrimary") is Color t)
            {
                int textRef = t.R | (t.G << 8) | (t.B << 16);
                DwmSetWindowAttribute(hwnd, 36, ref textRef, sizeof(int)); // DWMWA_TEXT_COLOR
            }
        }
    }

    public static Brush Brush(string key) => (Brush)Application.Current.FindResource(key);
    public static Color Color(string key) => (Color)Application.Current.FindResource("C." + key);
}
