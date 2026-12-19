using System.Windows.Controls;

namespace CleanAnalog.App.Modules.Cloud;

public partial class CloudView : UserControl
{
    public CloudView()
    {
        InitializeComponent();
        DataContext = CloudViewModel.Shared;
    }
}
