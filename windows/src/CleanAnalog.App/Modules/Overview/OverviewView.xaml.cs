using System.Windows.Controls;

namespace CleanAnalog.App.Modules.Overview;

public partial class OverviewView : UserControl
{
    public OverviewView()
    {
        InitializeComponent();
        DataContext = OverviewViewModel.Shared;
        IsVisibleChanged += (_, e) => { if (e.NewValue is true) OverviewViewModel.Shared.Activated(); };
    }
}
