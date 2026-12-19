using System.Windows.Controls;

namespace CleanAnalog.App.Modules.Permissions;

public partial class PermissionsView : UserControl
{
    public PermissionsView()
    {
        InitializeComponent();
        DataContext = PermissionsViewModel.Shared;
    }
}
