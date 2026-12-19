using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Localization;
using CleanAnalog.App.Theme;

namespace CleanAnalog.App.Shell;

public partial class MainWindow : Window
{
    /// <summary>Widest the page column gets with Tabs or Dock navigation.</summary>
    const double ColumnMax = 1200;
    /// <summary>Resizes that move the column at least this far glide (maximize, snap); smaller ones follow the edge.</summary>
    const double GlideThreshold = 24;

    readonly ShellViewModel _vm;
    readonly HashSet<ScrollViewer> _watched = [];
    double _side;
    long _followUntil;

    public MainWindow()
    {
        Motion.Refresh(); // settings are loaded now: apply the app's animation override before styles load
        InitializeComponent();
        var vm = _vm = new ShellViewModel();
        DataContext = vm;
        ThemeManager.ApplyTitleBar(this);
        // Motion: the new screen rises and fades in; a navigation style change makes the window "rebuild".
        // Both restart cleanly when the user switches quickly (Motion.Animate replaces running animations).
        vm.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(ShellViewModel.CurrentView))
            {
                WatchPage(vm.CurrentView);
                MoveColumn(TargetSide(), glide: false); // a new page arrives in its own column; ScreenEnter is the motion
                Motion.ScreenEnter(Host);
            }
            else if (e.PropertyName == nameof(ShellViewModel.NavStyle) && IsLoaded)
            {
                Motion.RebuildPulse(ShellRoot);
                // The sidebar's width animates for ~300 ms; the column follows it frame by frame meanwhile.
                _followUntil = Environment.TickCount64 + 450;
                MoveColumn(TargetSide(), glide: true);
            }
        };
        WatchPage(vm.CurrentView);
        MainColumn.SizeChanged += (_, _) =>
            MoveColumn(TargetSide(), glide: Environment.TickCount64 > _followUntil, threshold: GlideThreshold);
        Activated += (_, _) => vm.RefreshDisk();
        PreviewKeyDown += OnPreviewKeyDown;
        L.Changed += OnLanguageChanged;
        Closed += (_, _) => L.Changed -= OnLanguageChanged;
    }

    // ----- Language switch -----

    /// <summary>
    /// A language switch rebuilds the screens on a posted callback. Before that runs, a snapshot of the window
    /// is laid over it and fades out once the new screens are laid out, so the text cross-fades instead of jumping.
    /// Instant with animations off.
    /// </summary>
    void OnLanguageChanged()
    {
        if (!Dispatcher.CheckAccess() || !IsLoaded || !Motion.Enabled) return;
        double w = ShellRoot.ActualWidth, h = ShellRoot.ActualHeight;
        if (w < 1 || h < 1) return;
        var dpi = VisualTreeHelper.GetDpi(this);
        var bmp = new RenderTargetBitmap((int)Math.Ceiling(w * dpi.DpiScaleX), (int)Math.Ceiling(h * dpi.DpiScaleY),
            dpi.PixelsPerInchX, dpi.PixelsPerInchY, PixelFormats.Pbgra32);
        var dv = new DrawingVisual();
        using (var dc = dv.RenderOpen())
        {
            var rect = new Rect(0, 0, w, h);
            // Opaque first, so the new text does not show through the snapshot's transparent areas.
            if (Background != null) dc.DrawRectangle(Background, null, rect);
            dc.DrawRectangle(new VisualBrush(ShellRoot) { Stretch = Stretch.None, AlignmentX = AlignmentX.Left, AlignmentY = AlignmentY.Top }, null, rect);
        }
        bmp.Render(dv);
        bmp.Freeze();
        var shot = new Image { Source = bmp, Stretch = Stretch.Fill, IsHitTestVisible = false };
        Grid.SetColumnSpan(shot, Math.Max(1, ShellRoot.ColumnDefinitions.Count));
        Grid.SetRowSpan(shot, Math.Max(1, ShellRoot.RowDefinitions.Count));
        Panel.SetZIndex(shot, 10000);
        ShellRoot.Children.Add(shot);
        // Loaded priority runs after the posted rebuild (Normal) and its layout and render passes.
        Dispatcher.BeginInvoke(DispatcherPriority.Loaded, () =>
            Motion.Animate(shot, OpacityProperty, 0, Motion.EmphasizedMs + 120, Motion.EaseOut, from: 1,
                done: () => ShellRoot.Children.Remove(shot)));
    }

    // ----- Centred page column (Tabs and Dock) -----

    /// <summary>Side margin that centres the page: 0 with the sidebar, else (available - column) / 2.</summary>
    double TargetSide()
    {
        if (_vm.IsSidebar) return 0;
        double avail = MainColumn.ActualWidth;
        if (avail <= 0) return _side;
        double column = Math.Min(ColumnMax, NarrowWidth(_vm.CurrentView) ?? ColumnMax);
        return Math.Max(0, Math.Floor((avail - column) / 2));
    }

    /// <summary>
    /// Sets the column's side margins. With <paramref name="glide"/> the layout jumps once and a TranslateTransform
    /// starts at the old spot and eases to 0, so the page slides there without re-laying out every frame.
    /// The jump is known without a layout pass (new side - old side): the sidebar's own width animation starts
    /// from where it is, so the main column has not moved yet. Instant with animations off.
    /// </summary>
    void MoveColumn(double side, bool glide, double threshold = 0.5)
    {
        double delta = side - _side;
        if (Math.Abs(delta) < 0.5) return;
        var move = Motion.TransformsOf(Host).Move;
        if (glide && IsLoaded && Motion.Enabled && Math.Abs(delta) >= threshold)
        {
            double from = move.X - delta;
            if (Math.Abs(from) >= 0.5) Motion.Animate(move, TranslateTransform.XProperty, 0, Motion.EmphasizedMs, Motion.Smooth, from: from);
        }
        else if (!Motion.Enabled) Motion.Stop(move, TranslateTransform.XProperty);
        _side = side;
        Host.Margin = new Thickness(side, 0, side, 0);
    }

    /// <summary>
    /// Pages built as a narrow, left-aligned panel in a ScrollViewer (Settings, Screen Cleaning, Email set-up)
    /// get a column of that panel's width, so the whole page, header included, sits in the middle.
    /// </summary>
    static double? NarrowWidth(FrameworkElement? view)
    {
        if (view == null) return null;
        foreach (var sv in Descendants<ScrollViewer>(view))
            if (sv.Content is FrameworkElement c && c.HorizontalAlignment == HorizontalAlignment.Left
                && !double.IsInfinity(c.MaxWidth) && ShownWithin(sv, view))
                return c.MaxWidth + c.Margin.Left + c.Margin.Right;
        return null;
    }

    static bool ShownWithin(FrameworkElement el, FrameworkElement root)
    {
        for (DependencyObject? d = el; d != null; d = LogicalTreeHelper.GetParent(d))
        {
            if (d is UIElement u && u.Visibility != Visibility.Visible) return false;
            if (ReferenceEquals(d, root)) return true;
        }
        return true;
    }

    static IEnumerable<T> Descendants<T>(DependencyObject root) where T : DependencyObject
    {
        foreach (var child in LogicalTreeHelper.GetChildren(root))
        {
            if (child is not DependencyObject d) continue;
            if (d is T t) yield return t;
            if (d is ScrollViewer) continue; // the page's own scroller is as deep as we look
            foreach (var x in Descendants<T>(d)) yield return x;
        }
    }

    /// <summary>A page that swaps its narrow panel in or out (Email set-up and inbox) re-centres.</summary>
    void WatchPage(FrameworkElement? view)
    {
        if (view == null) return;
        foreach (var sv in Descendants<ScrollViewer>(view))
            if (_watched.Add(sv))
                sv.IsVisibleChanged += (_, _) =>
                {
                    if (ReferenceEquals(_vm.CurrentView, view)) MoveColumn(TargetSide(), glide: true);
                };
    }

    void OnPreviewKeyDown(object sender, KeyEventArgs e)
    {
        var dialogs = AppServices.Current.Dialogs;
        if (dialogs.Current != null)
        {
            if (e.Key == Key.Escape) { dialogs.Current.CancelCommand.Execute(null); e.Handled = true; }
            // Enter confirms, except when a button has the keyboard focus (e.g. Cancel): that button handles it.
            else if (e.Key == Key.Enter && Keyboard.FocusedElement is not System.Windows.Controls.Primitives.ButtonBase)
            { dialogs.Current.ConfirmCommand.Execute(null); e.Handled = true; }
        }
    }

    void DiskFooter_Click(object sender, MouseButtonEventArgs e) => AppServices.Current.Navigation.Go("spaceMap");
}
