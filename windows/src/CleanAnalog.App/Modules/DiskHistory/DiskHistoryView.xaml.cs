using System.Windows.Controls;

namespace CleanAnalog.App.Modules.DiskHistory;

public partial class DiskHistoryView : UserControl
{
    public DiskHistoryView()
    {
        InitializeComponent();
        DataContext = DiskHistoryViewModel.Shared;
        Chart.EventClicked += e => DiskHistoryViewModel.Shared.SelectEventCommand.Execute(e);
        Loaded += (_, _) => _ = DiskHistoryViewModel.Shared.LoadAsync();
    }
}
