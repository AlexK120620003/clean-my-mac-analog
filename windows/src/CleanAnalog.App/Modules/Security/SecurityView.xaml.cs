using System.Windows.Controls;

namespace CleanAnalog.App.Modules.Security;

public partial class SecurityView : UserControl
{
    public SecurityView()
    {
        InitializeComponent();
        DataContext = SecurityViewModel.Shared;
    }
}
