using System.Windows;
using System.Windows.Input;
using System.Windows.Media.Animation;
using CleanAnalog.App.Services;
using CleanAnalog.App.Theme;

namespace CleanAnalog.App.Shell;

public partial class MainWindow : Window
{
    public MainWindow()
    {
        InitializeComponent();
        var vm = new ShellViewModel();
        DataContext = vm;
        ThemeManager.ApplyTitleBar(this);
        // Fade the new screen in when navigation changes.
        vm.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(ShellViewModel.CurrentView))
                Host.BeginAnimation(OpacityProperty, new DoubleAnimation(0.4, 1, TimeSpan.FromMilliseconds(160)));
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
