using System.Windows.Controls;

namespace CleanAnalog.App.Modules.Browsers;

public partial class BrowsersView : UserControl
{
    public BrowsersView()
    {
        InitializeComponent();
        DataContext = BrowsersViewModel.Shared;
    }
}
