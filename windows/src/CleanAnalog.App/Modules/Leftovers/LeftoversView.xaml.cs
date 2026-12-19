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

    void OpenApps_Click(object sender, RoutedEventArgs e) => AppServices.Current.Navigation.Go("uninstaller");
}
