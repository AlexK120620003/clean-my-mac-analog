using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Media;
using System.Windows.Threading;
using CleanAnalog.App.Theme;

namespace CleanAnalog.App.Controls;

/// <summary>
/// Wraps a row of radio buttons (tabs, dock) and draws their selection as one pill that slides from the old
/// item to the new one (the Mac's matchedGeometryEffect pill). Put the items inside; give the buttons a
/// "*.Tracked" style so they do not draw their own selected background.
/// </summary>
public sealed class SelectionTrack : Grid
{
    readonly Border _pill = new()
    {
        HorizontalAlignment = HorizontalAlignment.Left,
        VerticalAlignment = VerticalAlignment.Top,
        IsHitTestVisible = false,
        Opacity = 0,
        Width = 0,
        Height = 0,
    };
    readonly TranslateTransform _move = new();
    FrameworkElement? _current;
    bool _queued, _queuedAnimate;

    public static readonly DependencyProperty PillStyleProperty = DependencyProperty.Register(nameof(PillStyle), typeof(Style), typeof(SelectionTrack),
        new PropertyMetadata(null, (d, e) => ((SelectionTrack)d)._pill.Style = e.NewValue as Style));

    public Style? PillStyle { get => (Style?)GetValue(PillStyleProperty); set => SetValue(PillStyleProperty, value); }

    public SelectionTrack()
    {
        _pill.RenderTransform = _move;
        Children.Add(_pill); // first child: drawn behind the items
        AddHandler(ToggleButton.CheckedEvent, new RoutedEventHandler((_, _) => Queue(animate: true)));
        AddHandler(ToggleButton.UncheckedEvent, new RoutedEventHandler((_, _) => Queue(animate: true)));
        SizeChanged += (_, _) => Queue(animate: false);
        IsVisibleChanged += (_, _) => Queue(animate: false);
        Loaded += (_, _) => Queue(animate: false);
    }

    void Queue(bool animate)
    {
        _queuedAnimate |= animate;
        if (_queued) return;
        _queued = true;
        // After layout, so new buttons have their positions.
        Dispatcher.InvokeAsync(() =>
        {
            _queued = false;
            var a = _queuedAnimate;
            _queuedAnimate = false;
            Update(a);
        }, DispatcherPriority.Loaded);
    }

    void Update(bool animate)
    {
        if (!IsLoaded || !IsVisible) return;
        var target = FindChecked(this);
        if (target == null)
        {
            Motion.Animate(_pill, OpacityProperty, 0, Motion.FastMs, Motion.EaseOut);
            Follow(null);
            return;
        }
        Point p;
        try { p = target.TransformToAncestor(this).Transform(new Point(0, 0)); }
        catch (InvalidOperationException) { return; }
        double w = target.ActualWidth, h = target.ActualHeight;

        bool slide = animate && _current != null && !ReferenceEquals(_current, target) && _current.IsVisible
                     && IsAncestorOf(_current) && _pill.Opacity > 0.5;
        double ms = slide ? Motion.SlideMs : 0;
        Motion.Animate(_move, TranslateTransform.XProperty, p.X, ms, Motion.Highlight);
        Motion.Animate(_move, TranslateTransform.YProperty, p.Y, ms, Motion.Highlight);
        Motion.Animate(_pill, WidthProperty, w, ms, Motion.Highlight);
        Motion.Animate(_pill, HeightProperty, h, ms, Motion.Highlight);
        if (_pill.Opacity < 1) Motion.Animate(_pill, OpacityProperty, 1, animate ? Motion.FastMs : 0, Motion.EaseOut);
        Follow(target);
    }

    void Follow(FrameworkElement? target)
    {
        if (ReferenceEquals(target, _current)) return;
        if (_current != null) _current.SizeChanged -= OnCurrentSizeChanged;
        _current = target;
        if (_current != null) _current.SizeChanged += OnCurrentSizeChanged;
    }

    void OnCurrentSizeChanged(object sender, SizeChangedEventArgs e) => Queue(animate: false);

    FrameworkElement? FindChecked(DependencyObject root)
    {
        int n = VisualTreeHelper.GetChildrenCount(root);
        for (int i = 0; i < n; i++)
        {
            var child = VisualTreeHelper.GetChild(root, i);
            if (ReferenceEquals(child, _pill)) continue;
            if (child is ToggleButton { IsChecked: true, IsVisible: true } tb) return tb;
            if (child is ToggleButton) continue;
            if (FindChecked(child) is { } found) return found;
        }
        return null;
    }
}
