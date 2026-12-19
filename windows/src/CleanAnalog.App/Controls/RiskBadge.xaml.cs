using System.Windows;
using System.Windows.Controls;
using CleanAnalog.Core.Models;

namespace CleanAnalog.App.Controls;

public partial class RiskBadge : UserControl
{
    public RiskBadge() { InitializeComponent(); }

    public static readonly DependencyProperty RiskProperty = DependencyProperty.Register(nameof(Risk), typeof(Risk), typeof(RiskBadge), new PropertyMetadata(Risk.Safe));
    public Risk Risk { get => (Risk)GetValue(RiskProperty); set => SetValue(RiskProperty, value); }
}
