using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;

namespace CleanAnalog.App.Modules.Email;

public partial class EmailView : UserControl
{
    public EmailView()
    {
        InitializeComponent();
        DataContext = EmailViewModel.Shared;
    }

    void Secret_Changed(object sender, RoutedEventArgs e) => EmailViewModel.Shared.ClientSecretInput = SecretBox.Password;

    static void OpenMenu(Button b)
    {
        if (b.ContextMenu == null) return;
        b.ContextMenu.DataContext = b.DataContext;
        b.ContextMenu.PlacementTarget = b;
        b.ContextMenu.Placement = PlacementMode.Bottom;
        b.ContextMenu.IsOpen = true;
    }

    void Account_Click(object sender, RoutedEventArgs e) => OpenMenu((Button)sender);
    void Unsubscribe_Click(object sender, RoutedEventArgs e) => OpenMenu((Button)sender);

    void Rows_KeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.Space || sender is not ListBox list) return;
        var picked = list.SelectedItems.OfType<EmailRowItem>().ToList();
        if (picked.Count == 0) return;
        var on = !picked.All(r => r.IsChecked);
        foreach (var r in picked) r.IsChecked = on;
        e.Handled = true;
    }
}
