using System.Windows;
using System.Windows.Controls;
using CleanAnalog.App.Services;

namespace CleanAnalog.App.Modules.Leftovers;

public partial class LeftoversView : UserControl
{
    public LeftoversView()
    {
        InitializeComponent();
        DataContext = LeftoversViewModel.Shared;
    }

    void OpenApps_Click(object sender, RoutedEventArgs e)
    {
        // A Broken filter or a search left from an earlier visit would hide most programs.
        CleanAnalog.App.Modules.Uninstaller.UninstallerViewModel.Shared.ShowAll();
        AppServices.Current.Navigation.Go("uninstaller");
    }

    void OpenBroken_Click(object sender, RoutedEventArgs e)
    {
        CleanAnalog.App.Modules.Uninstaller.UninstallerViewModel.Shared.ShowBroken();
        AppServices.Current.Navigation.Go("uninstaller");
    }
}
