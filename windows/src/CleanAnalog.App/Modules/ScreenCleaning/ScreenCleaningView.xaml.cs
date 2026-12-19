using System.Windows.Controls;

namespace CleanAnalog.App.Modules.ScreenCleaning;

public partial class ScreenCleaningView : UserControl
{
    public ScreenCleaningView()
    {
        InitializeComponent();
        DataContext = ScreenCleaningViewModel.Shared;
    }
}
