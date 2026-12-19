using System.Windows.Controls;

namespace CleanAnalog.App.Modules.AiClutter;

public partial class AiClutterView : UserControl
{
    public AiClutterView()
    {
        InitializeComponent();
        DataContext = AiClutterViewModel.Shared;
    }
}
