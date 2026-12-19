using System.Windows.Controls;

namespace CleanAnalog.App.Modules.Privacy;

public partial class PrivacyView : UserControl
{
    public PrivacyView()
    {
        InitializeComponent();
        DataContext = PrivacyViewModel.Shared;
    }
}
