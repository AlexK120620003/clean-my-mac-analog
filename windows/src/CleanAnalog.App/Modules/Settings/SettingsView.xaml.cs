using System.Windows.Controls;

namespace CleanAnalog.App.Modules.Settings;

public partial class SettingsView : UserControl
{
    public SettingsView()
    {
        InitializeComponent();
        DataContext = SettingsViewModel.Shared;
    }
}
