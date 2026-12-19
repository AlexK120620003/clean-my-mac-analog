using System.Windows;
using System.Windows.Controls;

namespace CleanAnalog.App.Modules.History;

public partial class HistoryView : UserControl
{
    public HistoryView()
    {
        InitializeComponent();
        DataContext = HistoryViewModel.Shared;
        Loaded += (_, _) => HistoryViewModel.Shared.Load();
    }
}
