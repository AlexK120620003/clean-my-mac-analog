using System.Windows.Controls;

namespace CleanAnalog.App.Modules.LargeFiles;

public partial class LargeFilesView : UserControl
{
    public LargeFilesView()
    {
        InitializeComponent();
        DataContext = LargeFilesViewModel.Shared;
    }
}
