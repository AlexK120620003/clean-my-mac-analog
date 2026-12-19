using System.Windows;
using System.Windows.Input;
using CleanAnalog.App.Services;
using CleanAnalog.App.Theme;

namespace CleanAnalog.App.Shell;

public partial class MainWindow : Window
{
    public MainWindow()
    {
        Motion.Refresh(); // settings are loaded now: apply the app's animation override before styles load
        InitializeComponent();
        var vm = new ShellViewModel();
        DataContext = vm;
        ThemeManager.ApplyTitleBar(this);
        // Motion: the new screen rises and fades in; a navigation style change makes the window "rebuild".
        // Both restart cleanly when the user switches quickly (Motion.Animate replaces running animations).
        vm.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(ShellViewModel.CurrentView)) Motion.ScreenEnter(Host);
            else if (e.PropertyName == nameof(ShellViewModel.NavStyle) && IsLoaded) Motion.RebuildPulse(ShellRoot);
        };
        Activated += (_, _) => vm.RefreshDisk();
        PreviewKeyDown += OnPreviewKeyDown;
    }

    void OnPreviewKeyDown(object sender, KeyEventArgs e)
    {
        var dialogs = AppServices.Current.Dialogs;
        if (dialogs.Current != null)
        {
            if (e.Key == Key.Escape) { dialogs.Current.CancelCommand.Execute(null); e.Handled = true; }
            else if (e.Key == Key.Enter) { dialogs.Current.ConfirmCommand.Execute(null); e.Handled = true; }
        }
    }

    void DiskFooter_Click(object sender, MouseButtonEventArgs e) => AppServices.Current.Navigation.Go("spaceMap");
}
