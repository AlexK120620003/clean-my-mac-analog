using System.Windows.Controls;

namespace CleanAnalog.App.Modules.Downloads;

public partial class DownloadsView : UserControl
{
    public DownloadsView()
    {
        InitializeComponent();
        DataContext = DownloadsViewModel.Shared;
    }
}
