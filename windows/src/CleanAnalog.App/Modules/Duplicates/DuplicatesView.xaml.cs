using System.Windows.Controls;
using System.Windows.Input;

namespace CleanAnalog.App.Modules.Duplicates;

public partial class DuplicatesView : UserControl
{
    public DuplicatesView()
    {
        InitializeComponent();
        DataContext = DuplicatesViewModel.Shared;
    }

    void Copies_DoubleClick(object sender, MouseButtonEventArgs e)
    {
        if (sender is ListBox lb && lb.SelectedItem is DupCopy c) DuplicatesViewModel.Shared.RevealCommand.Execute(c);
    }
}
