using System.Windows.Controls;
using System.Windows.Input;

namespace CleanAnalog.App.Modules.Duplicates;

public partial class DuplicatesView : UserControl
{
    public DuplicatesView()
    {
        InitializeComponent();
        DataContext = DuplicatesViewModel.Shared;
        // A drive may have come or gone since the screen was last open.
        IsVisibleChanged += (_, e) => { if (e.NewValue is true) DuplicatesViewModel.Shared.RefreshDrives(); };
    }

    void Copies_DoubleClick(object sender, MouseButtonEventArgs e)
    {
        if (sender is ListBox lb && lb.SelectedItem is DupCopy c) DuplicatesViewModel.Shared.RevealCommand.Execute(c);
    }
}
