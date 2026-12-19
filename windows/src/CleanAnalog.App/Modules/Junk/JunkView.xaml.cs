using System.Windows.Controls;

namespace CleanAnalog.App.Modules.Junk;

public partial class JunkView : UserControl
{
    public JunkView()
    {
        InitializeComponent();
        DataContext = JunkViewModel.Shared;
    }
}
