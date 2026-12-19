using System.Windows;
using System.Windows.Shapes;
using CleanAnalog.App.Services;
using CleanAnalog.App.Theme;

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
        Show(0);
    }

    void Show(int step)
    {
        _step = Math.Clamp(step, 0, Steps.Length - 1);
        for (int i = 0; i < Panels.Length; i++) Panels[i].Visibility = i == _step ? Visibility.Visible : Visibility.Collapsed;
        StepLabel.Text = Steps[_step].Label;
        StepTitle.Text = Steps[_step].Title;
        BackButton.Visibility = _step == 0 ? Visibility.Collapsed : Visibility.Visible;
        SkipButton.Visibility = _step == Steps.Length - 1 ? Visibility.Collapsed : Visibility.Visible;
        NextButton.Content = _step == Steps.Length - 1 ? "Start using CleanAnalog" : "Continue";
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
    public static void Show()
    {
        App.Instance.ShowMainWindow("overview");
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
        Modules.Settings.SettingsHooks.ShowOnboardingRequested += Onboarding.Show;
        var args = e.Args;
        bool quiet = args.Contains("--background") || args.Contains("--scheduled-cleanup") || args.Contains("--open");
        if (!args.Contains("--onboarding") && (quiet || AppServices.Current.Settings.OnboardingDone)) return;
        Application.Current.Dispatcher.BeginInvoke(Onboarding.Show, System.Windows.Threading.DispatcherPriority.ApplicationIdle);
    }
}
