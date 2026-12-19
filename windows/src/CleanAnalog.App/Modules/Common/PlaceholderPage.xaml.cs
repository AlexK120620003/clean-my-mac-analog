using System.Windows;
using System.Windows.Controls;

namespace CleanAnalog.App.Modules.Common;

/// <summary>Temporary screen for a module that is not built yet.</summary>
public partial class PlaceholderPage : UserControl
{
    public PlaceholderPage() { InitializeComponent(); }

    public static readonly DependencyProperty TitleProperty = DependencyProperty.Register(nameof(Title), typeof(string), typeof(PlaceholderPage));
    public static readonly DependencyProperty SubtitleProperty = DependencyProperty.Register(nameof(Subtitle), typeof(string), typeof(PlaceholderPage));
    public string? Title { get => (string?)GetValue(TitleProperty); set => SetValue(TitleProperty, value); }
    public string? Subtitle { get => (string?)GetValue(SubtitleProperty); set => SetValue(SubtitleProperty, value); }
}
