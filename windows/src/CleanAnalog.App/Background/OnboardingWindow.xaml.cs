using System.Windows;
using System.Windows.Documents;
using System.Windows.Shapes;
using CleanAnalog.App.Services;
using CleanAnalog.App.Theme;
using CleanAnalog.Core.Localization;

namespace CleanAnalog.App.Background;

/// <summary>First-run welcome (spec 28.3), adapted to Windows: UAC instead of Full Disk Access.</summary>
public partial class OnboardingWindow : Window
{
    static readonly (string Label, string Title)[] Steps =
    [
        ("WELCOME", "Welcome to CleanAnalog"),
        ("HOW IT WORKS", "Safe by default"),
        ("PERMISSIONS", "Some tasks ask Windows first"),
        ("IN THE BACKGROUND", "A small icon by the clock"),
        ("READY", "You are set"),
    ];

    int _step;
    UIElement[] Panels => [Step0, Step1, Step2, Step3, Step4];

    public OnboardingWindow()
    {
        InitializeComponent();
        SourceInitialized += (_, _) => ThemeManager.ApplyTitleBar(this);
        // Closing it with X also counts as seen: it should not come back at every start.
        Closed += (_, _) => Onboarding.MarkDone();
        FillDryRunPoint();
        Show(0);
    }

    /// <summary>Says what the Dry run setting really is (it can be off when the welcome is shown again).</summary>
    void FillDryRunPoint()
    {
        bool dry = AppServices.Current.Settings.DryRun;
        DryRunPoint.Inlines.Clear();
        DryRunPoint.Inlines.Add(new Bold(new Run(L.T(dry ? "Dry run is on." : "Dry run is off."))));
        DryRunPoint.Inlines.Add(new Run(" " + L.T(dry
            ? "Until you turn it off in Settings, cleanups only report what they would do."
            : "Cleanups remove what you confirm. Turn it on in Settings to see first what they would do.")));
    }

    void Show(int step)
    {
        _step = Math.Clamp(step, 0, Steps.Length - 1);
        for (int i = 0; i < Panels.Length; i++) Panels[i].Visibility = i == _step ? Visibility.Visible : Visibility.Collapsed;
        StepLabel.Text = L.T(Steps[_step].Label);
        StepTitle.Text = L.T(Steps[_step].Title);
        BackButton.Visibility = _step == 0 ? Visibility.Collapsed : Visibility.Visible;
        SkipButton.Visibility = _step == Steps.Length - 1 ? Visibility.Collapsed : Visibility.Visible;
        NextButton.Content = L.T(_step == Steps.Length - 1 ? "Start using CleanAnalog" : "Continue");
        Dots.Children.Clear();
        for (int i = 0; i < Steps.Length; i++)
            Dots.Children.Add(new Ellipse
            {
                Width = 7, Height = 7, Margin = new Thickness(0, 0, 6, 0),
                Fill = (System.Windows.Media.Brush)FindResource(i == _step ? "Accent" : "SeparatorStrong"),
            });
    }

    void Next_Click(object sender, RoutedEventArgs e)
    {
        if (_step < Steps.Length - 1) Show(_step + 1);
        else Finish();
    }

    void Back_Click(object sender, RoutedEventArgs e) => Show(_step - 1);
    void Skip_Click(object sender, RoutedEventArgs e) => Finish();

    void Finish()
    {
        Onboarding.MarkDone();
        Close();
    }
}

/// <summary>Shows the welcome once; "Show onboarding again" in Settings can call <see cref="Show"/>.</summary>
public static class Onboarding
{
    /// <summary>First start: the welcome over the Overview.</summary>
    public static void Show() => ShowCore("overview");

    /// <summary>Settings > "Show again": the welcome over the screen the user is on (Settings stays open).</summary>
    public static void ShowOverCurrent() => ShowCore(null);

    static void ShowCore(string? moduleId)
    {
        App.Instance.ShowMainWindow(moduleId);
        var w = new OnboardingWindow { Owner = Application.Current.MainWindow };
        w.ShowDialog();
    }

    internal static void MarkDone()
    {
        var s = AppServices.Current;
        if (s.Settings.OnboardingDone) return;
        s.Settings.OnboardingDone = true;
        s.SaveSettings();   // a --demo session keeps it in memory only
    }
}

/// <summary>First start without "--open": show the welcome over the main window. "--onboarding" forces it (testing).</summary>
public sealed class OnboardingStartupHook : IStartupHook
{
    public int Order => 30;

    public void OnStartup(StartupEventArgs e)
    {
        // Settings > "Show onboarding again".
        Modules.Settings.SettingsHooks.ShowOnboardingRequested += Onboarding.ShowOverCurrent;
        var args = e.Args;
        bool quiet = args.Contains("--background") || args.Contains("--scheduled-cleanup") || args.Contains("--open");
        if (!args.Contains("--onboarding") && (quiet || AppServices.Current.Settings.OnboardingDone)) return;
        Application.Current.Dispatcher.BeginInvoke(Onboarding.Show, System.Windows.Threading.DispatcherPriority.ApplicationIdle);
    }
}
