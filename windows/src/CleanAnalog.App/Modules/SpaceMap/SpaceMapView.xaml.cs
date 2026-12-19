using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Input;
using CleanAnalog.App.Services;
using CleanAnalog.Core.DiskMap;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Localization;

namespace CleanAnalog.App.Modules.SpaceMap;

public partial class SpaceMapView : UserControl
{
    // Segoe Fluent Icons
    const string GlyphFolder = "\uE8B7", GlyphFile = "\uE8A5", GlyphMany = "\uE8FD", GlyphLock = "\uE72E";

    SpaceMapViewModel Vm => SpaceMapViewModel.Shared;

    public SpaceMapView()
    {
        InitializeComponent();
        DataContext = SpaceMapViewModel.Shared;
        // A USB drive may have come or gone since the screen was last open.
        IsVisibleChanged += (_, e) => { if (e.NewValue is true) Vm.RefreshDrives(); };
        Map.NodeActivated += n => { if (n.CanOpen) Vm.Open(n); };
        Map.HoverChanged += n => HoverLine.Text = n == null
            ? L.T("Click a block to open it. Right-click for more.")
            : $"{AppServices.Current.Env.Pretty(n.FullPath)} · {Fmt.Bytes(n.Size)} · {n.KindText}";
    }

    void Map_RightClick(object sender, MouseButtonEventArgs e)
    {
        var n = Map.NodeAt(e.GetPosition(Map));
        if (n != null) ShowMenu(n, Map);
        e.Handled = true;
    }

    void List_RightClick(object sender, MouseButtonEventArgs e)
    {
        if (List.SelectedItem is DiskNode n) ShowMenu(n, List);
        e.Handled = true;
    }

    void List_DoubleClick(object sender, MouseButtonEventArgs e)
    {
        if (List.SelectedItem is DiskNode n)
        {
            if (n.CanOpen) Vm.Open(n);
            else if (n.Kind == DiskNodeKind.File) ShellActions.Reveal(n.FullPath);
        }
    }

    void ShowMenu(DiskNode n, FrameworkElement target)
    {
        var menu = new ContextMenu { PlacementTarget = target };
        if (n.CanOpen) menu.Items.Add(Item(L.T("Open"), () => Vm.Open(n)));
        if (n.Kind != DiskNodeKind.NoAccess) menu.Items.Add(Item(L.T("Reveal in Explorer"), () => ShellActions.Reveal(n.FullPath)));
        var why = Vm.ProtectedReason(n);
        var add = Item(why == null ? L.T("Add to Basket") : L.F("Protected: {0}", why), () => Vm.AddToBasket(n));
        add.IsEnabled = why == null;
        menu.Items.Add(add);
        menu.IsOpen = true;
    }

    static MenuItem Item(string header, Action a)
    {
        var mi = new MenuItem { Header = header };
        mi.Click += (_, _) => a();
        return mi;
    }

    internal static string Glyph(DiskNode n) => n.Kind switch
    {
        DiskNodeKind.Directory => GlyphFolder,
        DiskNodeKind.SmallFiles => GlyphMany,
        DiskNodeKind.NoAccess => GlyphLock,
        _ => GlyphFile,
    };
}

/// <summary>Breadcrumb text: the root shows as ~ or the drive.</summary>
public sealed class CrumbText : IValueConverter
{
    public static CrumbText Instance { get; } = new();
    public object Convert(object value, Type targetType, object parameter, CultureInfo culture) =>
        value is DiskNode n ? (n.IsRoot ? AppServices.Current.Env.Pretty(n.Name) : n.DisplayName) : "";
    public object ConvertBack(object value, Type targetType, object parameter, CultureInfo culture) => Binding.DoNothing;
}

public sealed class NodeGlyph : IValueConverter
{
    public static NodeGlyph Instance { get; } = new();
    public object Convert(object value, Type targetType, object parameter, CultureInfo culture) => value is DiskNode n ? SpaceMapView.Glyph(n) : "";
    public object ConvertBack(object value, Type targetType, object parameter, CultureInfo culture) => Binding.DoNothing;
}
