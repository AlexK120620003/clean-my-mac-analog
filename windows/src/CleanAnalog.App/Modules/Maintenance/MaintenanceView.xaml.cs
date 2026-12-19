using System.Windows.Controls;

namespace CleanAnalog.App.Modules.Maintenance;

public partial class MaintenanceView : UserControl
{
    public MaintenanceView()
    {
        InitializeComponent();
        DataContext = MaintenanceViewModel.Shared;
        IsVisibleChanged += (_, e) => { if (e.NewValue is true) MaintenanceViewModel.Shared.Activated(); };
    }
}
