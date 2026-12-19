using System.Windows;
using System.Windows.Threading;
using CleanAnalog.App.Services;
using CleanAnalog.App.Shell;
using CleanAnalog.App.Theme;
using CleanAnalog.Core.Localization;

namespace CleanAnalog.App;

public partial class App : Application
{
    /// <summary>Hooks other parts of the app run at startup (tray icon, background sampler, scheduled cleanup).</summary>
    public static event Action<StartupEventArgs>? Starting;
    /// <summary>Raised before the process exits.</summary>
    public static event Action? Exiting;

    MainWindow? _window;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        DispatcherUnhandledException += OnUnhandled;
        // --demo: demo machine for this run only; real settings are not touched.
        var services = new AppServices(demoSession: e.Args.Contains("--demo"));
        // UI language (English or Russian). Dates and numbers follow the UI language, never the
        // Windows region, so a Ukrainian Windows doesn't mix its month names into English text.
        L.Set(services.Settings.Language);
        ApplyCulture();
        FrameworkElement.LanguageProperty.OverrideMetadata(typeof(FrameworkElement),
            new FrameworkPropertyMetadata(System.Windows.Markup.XmlLanguage.GetLanguage(L.Culture.IetfLanguageTag)));
        L.Changed += () =>
        {
            ApplyCulture();
            var lang = System.Windows.Markup.XmlLanguage.GetLanguage(L.Culture.IetfLanguageTag);
            foreach (Window w in Windows) w.Language = lang;
        };
        services.SettingsChanged += () => L.Set(services.Settings.Language);
        ThemeManager.Initialize(services.Settings.Appearance);
        services.SettingsChanged += () => ThemeManager.Apply(services.Settings.Appearance);
        StartupHooks.RunAll(e);
        Starting?.Invoke(e);

        bool background = e.Args.Contains("--background") || e.Args.Contains("--scheduled-cleanup");
        // Dev/test switches: --open <moduleId> opens a screen, --scan also runs its Scan command,
        // --demo uses the demo machine without saving settings.
        var open = ArgValue(e.Args, "--open");
        if (!background) ShowMainWindow(open);
        if (open != null && e.Args.Contains("--scan"))
            Dispatcher.BeginInvoke(() =>
            {
                var view = (_window?.DataContext as ShellViewModel)?.CurrentView;
                var cmd = view?.DataContext?.GetType().GetProperty("ScanCommand")?.GetValue(view.DataContext) as System.Windows.Input.ICommand;
                if (cmd?.CanExecute(null) == true) cmd.Execute(null);
            }, DispatcherPriority.ApplicationIdle);
        else if (!e.Args.Contains("--scheduled-cleanup") && !services.Settings.ShowTrayIcon) ShowMainWindow();
    }

    /// <summary>Opens (or brings back) the main window, optionally on a module.</summary>
    public void ShowMainWindow(string? moduleId = null)
    {
        if (_window == null)
        {
            _window = new MainWindow();
            _window.Closed += (_, _) =>
            {
                _window = null;
                if (!AppServices.Current.Settings.ShowTrayIcon || !TrayPresent) Shutdown();
            };
            MainWindow = _window;
        }
        if (moduleId != null) AppServices.Current.Navigation.Go(moduleId);
        _window.Show();
        if (_window.WindowState == WindowState.Minimized) _window.WindowState = WindowState.Normal;
        _window.Activate();
    }

    /// <summary>Set by the tray icon when it is running, so closing the window keeps the app alive.</summary>
    public static bool TrayPresent { get; set; }

    static void ApplyCulture()
    {
        var c = L.Culture;
        System.Globalization.CultureInfo.DefaultThreadCurrentCulture = c;
        System.Globalization.CultureInfo.DefaultThreadCurrentUICulture = c;
        System.Globalization.CultureInfo.CurrentCulture = c;
        System.Globalization.CultureInfo.CurrentUICulture = c;
    }

    static string? ArgValue(string[] args, string name)
    {
        var i = Array.IndexOf(args, name);
        return i >= 0 && i + 1 < args.Length ? args[i + 1] : null;
    }

    public static App Instance => (App)Current;

    protected override void OnExit(ExitEventArgs e)
    {
        Exiting?.Invoke();
        base.OnExit(e);
    }

    void OnUnhandled(object sender, DispatcherUnhandledExceptionEventArgs e)
    {
        AppServices.Current?.Toasts.Error("Something went wrong: " + e.Exception.Message);
        try
        {
            var log = System.IO.Path.Combine(AppServices.Current?.DataDir ?? System.IO.Path.GetTempPath(), "Logs", "errors.log");
            System.IO.Directory.CreateDirectory(System.IO.Path.GetDirectoryName(log)!);
            System.IO.File.AppendAllText(log, $"{DateTime.Now:O} {e.Exception}\n\n");
        }
        catch { }
        e.Handled = true;
    }
}
