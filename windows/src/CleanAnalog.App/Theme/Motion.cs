using System.Collections.Specialized;
using System.Globalization;
using System.Runtime.CompilerServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Media;
using System.Windows.Media.Animation;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Motion;

namespace CleanAnalog.App.Theme;

/// <summary>Damped-spring easing in a fixed duration (see <see cref="MotionMath.Spring"/>). Damping 1 = SwiftUI .smooth.</summary>
public sealed class SpringEase : Freezable, IEasingFunction
{
    public static readonly DependencyProperty DampingProperty =
        DependencyProperty.Register(nameof(Damping), typeof(double), typeof(SpringEase), new PropertyMetadata(1.0));

    public double Damping { get => (double)GetValue(DampingProperty); set => SetValue(DampingProperty, value); }

    // Motion off: jump to the end. Read on every frame, so XAML storyboards follow the setting live.
    public double Ease(double normalizedTime) => Motion.Enabled ? MotionMath.Spring(normalizedTime, Damping) : 1;

    protected override Freezable CreateInstanceCore() => new SpringEase();
}

/// <summary>CSS-style cubic-bezier easing.</summary>
public sealed class CubicBezierEase : Freezable, IEasingFunction
{
    public static readonly DependencyProperty X1Property = DependencyProperty.Register(nameof(X1), typeof(double), typeof(CubicBezierEase), new PropertyMetadata(0.2));
    public static readonly DependencyProperty Y1Property = DependencyProperty.Register(nameof(Y1), typeof(double), typeof(CubicBezierEase), new PropertyMetadata(0.0));
    public static readonly DependencyProperty X2Property = DependencyProperty.Register(nameof(X2), typeof(double), typeof(CubicBezierEase), new PropertyMetadata(0.0));
    public static readonly DependencyProperty Y2Property = DependencyProperty.Register(nameof(Y2), typeof(double), typeof(CubicBezierEase), new PropertyMetadata(1.0));

    public double X1 { get => (double)GetValue(X1Property); set => SetValue(X1Property, value); }
    public double Y1 { get => (double)GetValue(Y1Property); set => SetValue(Y1Property, value); }
    public double X2 { get => (double)GetValue(X2Property); set => SetValue(X2Property, value); }
    public double Y2 { get => (double)GetValue(Y2Property); set => SetValue(Y2Property, value); }

    public double Ease(double normalizedTime) => Motion.Enabled ? MotionMath.CubicBezier(normalizedTime, X1, Y1, X2, Y2) : 1;

    protected override Freezable CreateInstanceCore() => new CubicBezierEase();
}

/// <summary>How <see cref="Motion.ShownProperty"/> brings an element in and out.</summary>
public enum ShowStyle
{
    /// <summary>Opacity only.</summary>
    Fade,
    /// <summary>Fade and lift 10 px (results, cards).</summary>
    Rise,
    /// <summary>Fade and drop 6 px from above (expanding a group).</summary>
    Expand,
    /// <summary>Width from 0 to the element's own Width (the sidebar).</summary>
    Width,
}

public enum CountFormat { Number, Bytes, Percent, Integer }

/// <summary>Animations: follow Windows "Animation effects", always on, or off.</summary>
public enum MotionMode { System, On, Off }

/// <summary>
/// The app's motion system: shared durations and easings (also in Motion.xaml), a few animation helpers and
/// attached properties views can use without code:
/// <list type="bullet">
/// <item><c>t:Motion.Shown</c> + <c>t:Motion.ShowStyle</c>: animated show/hide instead of a Visibility binding.</item>
/// <item><c>t:Motion.Stagger</c> on an ItemsControl/ListBox: rows fade and lift in one after another after a scan.</item>
/// <item><c>t:Motion.CountTo</c> + <c>t:Motion.CountFormat</c> on a TextBlock: numbers count up smoothly.</item>
/// <item><c>t:Motion.Reveal</c>: fade and lift once when first loaded (+ <c>t:Motion.RevealDelay</c>).</item>
/// <item><c>t:Motion.HoverLift</c>: a clickable card rises 2 px under the mouse.</item>
/// </list>
/// Everything respects Windows "Animation effects": when it is off, values jump to their end state.
/// Only opacity and render transforms are animated (no layout), except the sidebar width.
/// </summary>
public static class Motion
{
    // ----- Durations (ms), after the Mac's Motion.swift -----
    public const double FastMs = 120;
    public const double StandardMs = 220;
    public const double EmphasizedMs = 320;
    public const double RevealMs = 420;
    /// <summary>Selection pills sliding between tabs (Motion.highlight, spring response 0.34).</summary>
    public const double SlideMs = 340;
    /// <summary>Things leaving: a little quicker than arriving.</summary>
    public const double ExitMs = 160;

    // ----- System setting -----
    static bool? _enabled;

    /// <summary>
    /// Whether anything moves. With <see cref="Mode"/> = System (the default) this follows Windows
    /// "Animation effects" (Settings > Accessibility > Visual effects; SystemParameters.ClientAreaAnimation and
    /// UISettings.AnimationsEnabled). Followed live by code-driven motion; XAML storyboards read their
    /// durations once, when the styles first load.
    /// </summary>
    public static bool Enabled => _enabled ??= Read();

    public static event Action? EnabledChanged;

    /// <summary>Module-state key for <see cref="Mode"/> (AppServices.GetState/SetState).</summary>
    public const string ModeStateKey = "motion.mode";

    /// <summary>
    /// App override: follow Windows, always animate, or never. Persisted in module state, so a Settings row can
    /// bind to it. The environment variable CLEANANALOG_MOTION=on|off|system wins (testing).
    /// </summary>
    public static MotionMode Mode
    {
        get
        {
            if (ParseMode(Environment.GetEnvironmentVariable("CLEANANALOG_MOTION")) is { } env) return env;
            try { return ParseMode(AppServices.Current?.GetState(ModeStateKey)) ?? MotionMode.System; }
            catch { return MotionMode.System; }
        }
        set
        {
            AppServices.Current?.SetState(ModeStateKey, value == MotionMode.System ? null : value.ToString().ToLowerInvariant());
            Refresh();
        }
    }

    static MotionMode? ParseMode(string? s) => s?.Trim().ToLowerInvariant() switch
    {
        "on" or "1" or "true" => MotionMode.On,
        "off" or "0" or "false" => MotionMode.Off,
        "system" => MotionMode.System,
        _ => null,
    };

    /// <summary>The Windows "Animation effects" setting itself.</summary>
    public static bool SystemAnimationsOn
    {
        get
        {
            bool on = true;
            try { on = SystemParameters.ClientAreaAnimation; } catch { }
            try { on &= new global::Windows.UI.ViewManagement.UISettings().AnimationsEnabled; } catch { }
            return on;
        }
    }

    static Motion()
    {
        SystemParameters.StaticPropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(SystemParameters.ClientAreaAnimation)) Refresh();
        };
    }

    /// <summary>Reads the setting again (called automatically when Windows' setting or <see cref="Mode"/> changes).</summary>
    public static void Refresh()
    {
        var now = Read();
        if (now == _enabled) return;
        _enabled = now;
        EnabledChanged?.Invoke();
    }

    static bool Read() => Mode switch
    {
        MotionMode.On => true,
        MotionMode.Off => false,
        _ => SystemAnimationsOn,
    };

    // x:Static targets for Motion.xaml. Always the full length: XAML reads them once, so motion on/off is
    // applied live by the easings (SpringEase/CubicBezierEase jump to the end while motion is off).
    public static Duration Fast => new(TimeSpan.FromMilliseconds(FastMs));
    public static Duration Standard => new(TimeSpan.FromMilliseconds(StandardMs));
    public static Duration Emphasized => new(TimeSpan.FromMilliseconds(EmphasizedMs));
    public static Duration RevealDuration => new(TimeSpan.FromMilliseconds(RevealMs));

    // ----- Easings -----
    public static IEasingFunction Smooth { get; } = Frozen(new SpringEase { Damping = 1.0 });
    public static IEasingFunction Snappy { get; } = Frozen(new SpringEase { Damping = 0.9 });
    public static IEasingFunction Highlight { get; } = Frozen(new SpringEase { Damping = 0.82 });
    public static IEasingFunction EaseOut { get; } = Frozen(new CubicBezierEase { X1 = 0.2, Y1 = 0, X2 = 0, Y2 = 1 });
    public static IEasingFunction EaseIn { get; } = Frozen(new CubicBezierEase { X1 = 0.4, Y1 = 0, X2 = 1, Y2 = 1 });

    static IEasingFunction Frozen<T>(T f) where T : Freezable, IEasingFunction { f.Freeze(); return f; }

    // ----- Core helper -----
    static readonly ConditionalWeakTable<DependencyObject, Dictionary<DependencyProperty, AnimationClock>> Clocks = new();

    /// <summary>
    /// Animates a double property to <paramref name="to"/>, starting from where it is now (or
    /// <paramref name="from"/>), replacing any animation already running on it so fast changes retarget cleanly.
    /// With motion off it jumps. <paramref name="done"/> runs only if this animation was not replaced.
    /// FillBehavior.Stop hands the property back to its normal value at the end (for decorative transitions).
    /// </summary>
    public static void Animate(DependencyObject target, DependencyProperty dp, double to, double ms, IEasingFunction? ease = null,
        double? from = null, double delayMs = 0, Action? done = null, FillBehavior fill = FillBehavior.HoldEnd)
    {
        if (target is not IAnimatable animatable) return;
        if (target is Freezable { IsFrozen: true }) return;
        bool live = Enabled && ms > 0;
        AnimationTimeline anim;
        if (live && delayMs > 0 && from is { } start)
        {
            // Hold the start value through the delay (a plain BeginTime would show the old value meanwhile).
            var k = new DoubleAnimationUsingKeyFrames { Duration = TimeSpan.FromMilliseconds(delayMs + ms), FillBehavior = fill };
            k.KeyFrames.Add(new DiscreteDoubleKeyFrame(start, KeyTime.FromTimeSpan(TimeSpan.Zero)));
            k.KeyFrames.Add(new DiscreteDoubleKeyFrame(start, KeyTime.FromTimeSpan(TimeSpan.FromMilliseconds(delayMs))));
            k.KeyFrames.Add(new EasingDoubleKeyFrame(to, KeyTime.FromTimeSpan(TimeSpan.FromMilliseconds(delayMs + ms)), ease ?? Smooth));
            anim = k;
        }
        else
        {
            anim = new DoubleAnimation
            {
                To = to,
                From = live ? from : null,
                Duration = TimeSpan.FromMilliseconds(live ? ms : 0),
                BeginTime = TimeSpan.FromMilliseconds(live ? Math.Max(0, delayMs) : 0),
                EasingFunction = live ? ease ?? Smooth : null,
                FillBehavior = fill,
            };
        }
        var clock = anim.CreateClock();
        var map = Clocks.GetOrCreateValue(target);
        map[dp] = clock;
        if (done != null)
            clock.Completed += (_, _) =>
            {
                if (map.TryGetValue(dp, out var current) && ReferenceEquals(current, clock)) done();
            };
        animatable.ApplyAnimationClock(dp, clock, HandoffBehavior.SnapshotAndReplace);
    }

    /// <summary>Removes any animation on the property so its normal value shows again.</summary>
    public static void Stop(DependencyObject target, DependencyProperty dp)
    {
        if (target is not IAnimatable a) return;
        if (Clocks.TryGetValue(target, out var map)) map.Remove(dp);
        a.ApplyAnimationClock(dp, null);
    }

    // ----- Render transforms -----
    static readonly DependencyProperty MotionTransformProperty =
        DependencyProperty.RegisterAttached("MotionTransform", typeof(TransformGroup), typeof(Motion));

    /// <summary>A scale and a translate owned by the motion system, added after any transform the element already has.</summary>
    public static (ScaleTransform Scale, TranslateTransform Move) TransformsOf(UIElement el)
    {
        if (el.GetValue(MotionTransformProperty) is TransformGroup mine && ReferenceEquals(el.RenderTransform, mine))
            return ((ScaleTransform)mine.Children[^2], (TranslateTransform)mine.Children[^1]);
        var group = new TransformGroup();
        var existing = el.RenderTransform;
        if (existing != null && !ReferenceEquals(existing, Transform.Identity)) group.Children.Add(existing);
        var scale = new ScaleTransform();
        var move = new TranslateTransform();
        group.Children.Add(scale);
        group.Children.Add(move);
        el.RenderTransform = group;
        el.SetValue(MotionTransformProperty, group);
        return (scale, move);
    }

    static void Scale(UIElement el, double to, double ms, IEasingFunction ease, double? from = null, Action? done = null, FillBehavior fill = FillBehavior.HoldEnd)
    {
        var (s, _) = TransformsOf(el);
        if (el.RenderTransformOrigin == default) el.RenderTransformOrigin = new Point(0.5, 0.5);
        Animate(s, ScaleTransform.ScaleXProperty, to, ms, ease, from, fill: fill);
        Animate(s, ScaleTransform.ScaleYProperty, to, ms, ease, from, done: done, fill: fill);
    }

    static void MoveY(UIElement el, double to, double ms, IEasingFunction ease, double? from = null, double delayMs = 0, FillBehavior fill = FillBehavior.HoldEnd)
        => Animate(TransformsOf(el).Move, TranslateTransform.YProperty, to, ms, ease, from, delayMs, fill: fill);

    static void StopTransforms(UIElement el)
    {
        if (el.GetValue(MotionTransformProperty) is not TransformGroup || !ReferenceEquals(el.RenderTransform, el.GetValue(MotionTransformProperty))) return;
        var (s, m) = TransformsOf(el);
        Stop(s, ScaleTransform.ScaleXProperty);
        Stop(s, ScaleTransform.ScaleYProperty);
        Stop(m, TranslateTransform.XProperty);
        Stop(m, TranslateTransform.YProperty);
    }

    // ----- Ready-made moves -----

    /// <summary>A new screen: rises 12 px while fading in (Mac tideScreen; no scale, it upsets scroll offsets there).</summary>
    public static void ScreenEnter(UIElement host)
    {
        Animate(host, UIElement.OpacityProperty, 1, EmphasizedMs, Smooth, from: 0);
        MoveY(host, 0, EmphasizedMs + 60, Smooth, from: 12);
    }

    /// <summary>The window re-laying itself out (navigation style change): dips back and settles (Mac RebuildPulse).</summary>
    public static void RebuildPulse(UIElement root)
    {
        Scale(root, 1, 500, Snappy, from: 0.965);
        Animate(root, UIElement.OpacityProperty, 1, 380, Smooth, from: 0.55);
    }

    /// <summary>Toast arriving from below.</summary>
    public static void ToastIn(UIElement el)
    {
        Animate(el, UIElement.OpacityProperty, 1, StandardMs, EaseOut, from: 0);
        MoveY(el, 0, EmphasizedMs + 60, Smooth, from: 18);
        Scale(el, 1, EmphasizedMs, Snappy, from: 0.97);
    }

    /// <summary>The toast text changed while it was showing.</summary>
    public static void ToastBump(UIElement el)
    {
        Animate(el, UIElement.OpacityProperty, 1, StandardMs, EaseOut, from: 0.35);
        MoveY(el, 0, StandardMs, Smooth, from: 6);
    }

    public static void ToastOut(UIElement el, Action done)
    {
        Animate(el, UIElement.OpacityProperty, 0, ExitMs + 40, EaseIn, done: done);
        MoveY(el, 10, ExitMs + 40, EaseIn);
    }

    /// <summary>Dialog: scrim fades, the card scales up from 0.96.</summary>
    public static void DialogIn(UIElement? scrim, UIElement card)
    {
        if (scrim != null) Animate(scrim, UIElement.OpacityProperty, 1, StandardMs, EaseOut, from: 0);
        Animate(card, UIElement.OpacityProperty, 1, StandardMs - 40, EaseOut, from: 0);
        Scale(card, 1, EmphasizedMs, Snappy, from: 0.96);
    }

    public static void DialogOut(UIElement? scrim, UIElement card, Action done)
    {
        Animate(card, UIElement.OpacityProperty, 0, ExitMs, EaseIn, done: scrim == null ? done : null);
        Scale(card, 0.97, ExitMs, EaseIn);
        if (scrim != null) Animate(scrim, UIElement.OpacityProperty, 0, ExitMs + 60, EaseIn, done: done);
    }

    public static void ResetPresence(UIElement? el)
    {
        if (el == null) return;
        Stop(el, UIElement.OpacityProperty);
        StopTransforms(el);
    }

    // ----- Shown: animated show / hide -----

    public static readonly DependencyProperty ShowStyleProperty =
        DependencyProperty.RegisterAttached("ShowStyle", typeof(ShowStyle), typeof(Motion), new PropertyMetadata(ShowStyle.Fade));
    public static ShowStyle GetShowStyle(DependencyObject d) => (ShowStyle)d.GetValue(ShowStyleProperty);
    public static void SetShowStyle(DependencyObject d, ShowStyle v) => d.SetValue(ShowStyleProperty, v);

    /// <summary>Bind instead of Visibility: true shows, false hides, with the element's <see cref="ShowStyleProperty"/>.</summary>
    public static readonly DependencyProperty ShownProperty =
        DependencyProperty.RegisterAttached("Shown", typeof(bool?), typeof(Motion), new PropertyMetadata(null, OnShownChanged));
    public static bool? GetShown(DependencyObject d) => (bool?)d.GetValue(ShownProperty);
    public static void SetShown(DependencyObject d, bool? v) => d.SetValue(ShownProperty, v);

    static readonly DependencyProperty TargetShownProperty =
        DependencyProperty.RegisterAttached("TargetShown", typeof(bool?), typeof(Motion), new PropertyMetadata(null));
    static readonly DependencyProperty ShownContextProperty =
        DependencyProperty.RegisterAttached("ShownContext", typeof(object), typeof(Motion), new PropertyMetadata(null));

    static void OnShownChanged(DependencyObject d, DependencyPropertyChangedEventArgs e)
    {
        if (d is not FrameworkElement fe || e.NewValue is not bool show) return;
        // A recycled list row got a new item: show its state at once instead of animating it.
        bool recycled = fe.ReadLocalValue(ShownContextProperty) != DependencyProperty.UnsetValue
                        && !ReferenceEquals(fe.GetValue(ShownContextProperty), fe.DataContext);
        fe.SetValue(ShownContextProperty, fe.DataContext);
        Show(fe, show, GetShowStyle(fe), animate: !recycled);
    }

    /// <summary>Shows or hides <paramref name="el"/> with a short transition. The first call, and calls before it is loaded, are instant.</summary>
    public static void Show(FrameworkElement el, bool show, ShowStyle style = ShowStyle.Fade, bool animate = true)
    {
        var prev = (bool?)el.GetValue(TargetShownProperty);
        el.SetValue(TargetShownProperty, show);
        if (prev == show && (show ? el.Visibility == Visibility.Visible : el.Visibility != Visibility.Visible)) return;
        bool live = animate && prev != null && el.IsLoaded && Enabled
                    && (VisualTreeHelper.GetParent(el) is not UIElement p || p.IsVisible);
        if (show)
        {
            bool wasHidden = el.Visibility != Visibility.Visible;
            el.Visibility = Visibility.Visible;
            el.IsHitTestVisible = true;
            if (!live) { ResetShow(el, style); return; }
            switch (style)
            {
                case ShowStyle.Width:
                    Animate(el, FrameworkElement.WidthProperty, FullWidth(el), 300, Smooth, from: wasHidden ? 0 : null,
                        done: () => { if (GetTarget(el) == true) Stop(el, FrameworkElement.WidthProperty); });
                    break;
                case ShowStyle.Rise:
                    Animate(el, UIElement.OpacityProperty, 1, RevealMs - 100, Smooth, from: wasHidden ? 0 : null);
                    MoveY(el, 0, RevealMs, Smooth, from: wasHidden ? 10 : null);
                    break;
                case ShowStyle.Expand:
                    Animate(el, UIElement.OpacityProperty, 1, StandardMs, EaseOut, from: wasHidden ? 0 : null);
                    MoveY(el, 0, StandardMs + 60, Smooth, from: wasHidden ? -6 : null);
                    break;
                default:
                    Animate(el, UIElement.OpacityProperty, 1, StandardMs, Smooth, from: wasHidden ? 0 : null);
                    break;
            }
        }
        else
        {
            if (!live) { el.Visibility = Visibility.Collapsed; ResetShow(el, style); return; }
            el.IsHitTestVisible = false;
            void Collapse()
            {
                if (GetTarget(el) != false) return;
                el.Visibility = Visibility.Collapsed;
                ResetShow(el, style);
            }
            switch (style)
            {
                case ShowStyle.Width:
                    Animate(el, FrameworkElement.WidthProperty, 0, 260, Smooth, done: Collapse);
                    break;
                case ShowStyle.Expand:
                    Animate(el, UIElement.OpacityProperty, 0, FastMs, EaseIn, done: Collapse);
                    MoveY(el, -4, FastMs, EaseIn);
                    break;
                default:
                    Animate(el, UIElement.OpacityProperty, 0, ExitMs, EaseIn, done: Collapse);
                    break;
            }
        }
    }

    static bool? GetTarget(FrameworkElement el) => (bool?)el.GetValue(TargetShownProperty);

    static double FullWidth(FrameworkElement el)
        => el.ReadLocalValue(FrameworkElement.WidthProperty) is double w && !double.IsNaN(w) ? w : Math.Max(el.ActualWidth, el.DesiredSize.Width);

    static void ResetShow(FrameworkElement el, ShowStyle style)
    {
        Stop(el, UIElement.OpacityProperty);
        if (style == ShowStyle.Width) Stop(el, FrameworkElement.WidthProperty);
        StopTransforms(el);
    }

    // ----- Reveal once -----

    public static readonly DependencyProperty RevealProperty =
        DependencyProperty.RegisterAttached("Reveal", typeof(bool), typeof(Motion), new PropertyMetadata(false, OnRevealChanged));
    public static bool GetReveal(DependencyObject d) => (bool)d.GetValue(RevealProperty);
    public static void SetReveal(DependencyObject d, bool v) => d.SetValue(RevealProperty, v);

    public static readonly DependencyProperty RevealDelayProperty =
        DependencyProperty.RegisterAttached("RevealDelay", typeof(double), typeof(Motion), new PropertyMetadata(0.0));
    public static double GetRevealDelay(DependencyObject d) => (double)d.GetValue(RevealDelayProperty);
    public static void SetRevealDelay(DependencyObject d, double v) => d.SetValue(RevealDelayProperty, v);

    static void OnRevealChanged(DependencyObject d, DependencyPropertyChangedEventArgs e)
    {
        if (d is not FrameworkElement fe || e.NewValue is not true) return;
        void OnLoaded(object? s, RoutedEventArgs a)
        {
            fe.Loaded -= OnLoaded;
            var delay = GetRevealDelay(fe);
            Animate(fe, UIElement.OpacityProperty, 1, RevealMs - 80, Smooth, from: 0, delayMs: delay, fill: FillBehavior.Stop);
            MoveY(fe, 0, RevealMs, Smooth, from: 10, delayMs: delay, fill: FillBehavior.Stop);
        }
        fe.Loaded += OnLoaded;
    }

    // ----- Hover lift (clickable cards) -----

    public static readonly DependencyProperty HoverLiftProperty =
        DependencyProperty.RegisterAttached("HoverLift", typeof(bool), typeof(Motion), new PropertyMetadata(false, OnHoverLiftChanged));
    public static bool GetHoverLift(DependencyObject d) => (bool)d.GetValue(HoverLiftProperty);
    public static void SetHoverLift(DependencyObject d, bool v) => d.SetValue(HoverLiftProperty, v);

    static void OnHoverLiftChanged(DependencyObject d, DependencyPropertyChangedEventArgs e)
    {
        if (d is not UIElement el || e.NewValue is not true) return;
        el.MouseEnter += (_, _) => MoveY(el, -2, FastMs, EaseOut);
        el.MouseLeave += (_, _) => MoveY(el, 0, StandardMs, Smooth);
        el.PreviewMouseLeftButtonDown += (_, _) => MoveY(el, 0, FastMs, EaseOut);
    }

    // ----- Tracked selection marker (tabs / dock: a sliding pill draws the selection instead) -----

    public static readonly DependencyProperty TrackedSelectionProperty =
        DependencyProperty.RegisterAttached("TrackedSelection", typeof(bool), typeof(Motion), new PropertyMetadata(false));
    public static bool GetTrackedSelection(DependencyObject d) => (bool)d.GetValue(TrackedSelectionProperty);
    public static void SetTrackedSelection(DependencyObject d, bool v) => d.SetValue(TrackedSelectionProperty, v);

    // ----- Staggered list rows -----

    public static readonly DependencyProperty StaggerProperty =
        DependencyProperty.RegisterAttached("Stagger", typeof(bool), typeof(Motion), new PropertyMetadata(false, OnStaggerChanged));
    public static bool GetStagger(DependencyObject d) => (bool)d.GetValue(StaggerProperty);
    public static void SetStagger(DependencyObject d, bool v) => d.SetValue(StaggerProperty, v);

    /// <summary>Lists longer than this appear at once.</summary>
    public const int StaggerMaxItems = 500;

    sealed class StaggerState(ItemsControl owner)
    {
        long _armedAt = long.MinValue;
        readonly HashSet<DependencyObject> _done = [];
        int _count;

        public void Arm()
        {
            long now = Environment.TickCount64;
            if (now - _armedAt > 600) { _done.Clear(); _count = 0; }
            _armedAt = now;
        }

        public void Run()
        {
            if (Environment.TickCount64 - _armedAt > 600 || !Enabled) return;
            var items = owner.Items;
            if (items.Count > StaggerMaxItems) { _armedAt = long.MinValue; return; }
            var gen = owner.ItemContainerGenerator;
            // Only realized containers exist in a virtualized list: those are the visible rows.
            for (int i = 0; i < items.Count && i < 60; i++)
            {
                if (gen.ContainerFromIndex(i) is not UIElement c || !_done.Add(c)) continue;
                var delay = MotionMath.StaggerDelayMs(_count++);
                if (delay < 0) { _armedAt = long.MinValue; return; }
                Animate(c, UIElement.OpacityProperty, 1, StandardMs + 60, Smooth, from: 0, delayMs: delay, fill: FillBehavior.Stop);
                MoveY(c, 0, RevealMs - 60, Smooth, from: 8, delayMs: delay, fill: FillBehavior.Stop);
            }
        }
    }

    static void OnStaggerChanged(DependencyObject d, DependencyPropertyChangedEventArgs e)
    {
        if (d is not ItemsControl ic || e.NewValue is not true) return;
        var state = new StaggerState(ic);
        ((INotifyCollectionChanged)ic.Items).CollectionChanged += (_, a) =>
        {
            if (a.Action is NotifyCollectionChangedAction.Reset or NotifyCollectionChangedAction.Add) state.Arm();
        };
        ic.ItemContainerGenerator.StatusChanged += (_, _) =>
        {
            if (ic.ItemContainerGenerator.Status == GeneratorStatus.ContainersGenerated) state.Run();
        };
    }

    // ----- Count-up numbers -----

    /// <summary>Set on a TextBlock (instead of binding Text): the number glides to each new value.</summary>
    public static readonly DependencyProperty CountToProperty =
        DependencyProperty.RegisterAttached("CountTo", typeof(double), typeof(Motion), new PropertyMetadata(double.NaN, OnCountToChanged));
    public static double GetCountTo(DependencyObject d) => (double)d.GetValue(CountToProperty);
    public static void SetCountTo(DependencyObject d, double v) => d.SetValue(CountToProperty, v);

    public static readonly DependencyProperty CountFormatProperty =
        DependencyProperty.RegisterAttached("CountFormat", typeof(CountFormat), typeof(Motion), new PropertyMetadata(CountFormat.Number, (d, _) => WriteCount(d)));
    public static CountFormat GetCountFormat(DependencyObject d) => (CountFormat)d.GetValue(CountFormatProperty);
    public static void SetCountFormat(DependencyObject d, CountFormat v) => d.SetValue(CountFormatProperty, v);

    /// <summary>Count up from zero the first time the label appears (default true).</summary>
    public static readonly DependencyProperty CountOnAppearProperty =
        DependencyProperty.RegisterAttached("CountOnAppear", typeof(bool), typeof(Motion), new PropertyMetadata(true));
    public static bool GetCountOnAppear(DependencyObject d) => (bool)d.GetValue(CountOnAppearProperty);
    public static void SetCountOnAppear(DependencyObject d, bool v) => d.SetValue(CountOnAppearProperty, v);

    static readonly DependencyProperty CountShownProperty =
        DependencyProperty.RegisterAttached("CountShown", typeof(double), typeof(Motion), new PropertyMetadata(double.NaN, (d, _) => WriteCount(d)));
    static readonly DependencyProperty CountContextProperty =
        DependencyProperty.RegisterAttached("CountContext", typeof(object), typeof(Motion), new PropertyMetadata(null));
    static readonly DependencyProperty CountPendingProperty =
        DependencyProperty.RegisterAttached("CountPending", typeof(bool), typeof(Motion), new PropertyMetadata(false));

    static void OnCountToChanged(DependencyObject d, DependencyPropertyChangedEventArgs e)
    {
        if (d is not TextBlock tb) return;
        double to = (double)e.NewValue;
        if (double.IsNaN(to)) return;
        double shown = (double)tb.GetValue(CountShownProperty);
        bool first = double.IsNaN(shown);
        bool recycled = !first && !ReferenceEquals(tb.GetValue(CountContextProperty), tb.DataContext);
        tb.SetValue(CountContextProperty, tb.DataContext);

        bool countUp = first && GetCountOnAppear(tb) && Enabled;
        if (!tb.IsLoaded)
        {
            // Waiting to count up on Loaded: it reads the latest target then.
            if ((bool)tb.GetValue(CountPendingProperty) && !recycled) return;
            if (countUp)
            {
                SnapCount(tb, 0);
                tb.SetValue(CountPendingProperty, true);
                tb.Loaded -= OnCountLoaded;
                tb.Loaded += OnCountLoaded;
            }
            else
            {
                tb.SetValue(CountPendingProperty, false);
                tb.Loaded -= OnCountLoaded;
                SnapCount(tb, to);
            }
            return;
        }
        if (recycled) { SnapCount(tb, to); return; }
        if (first)
        {
            if (countUp) Animate(tb, CountShownProperty, to, MotionMath.CountUpDurationMs(0, to, first: true), Smooth, from: 0);
            else SnapCount(tb, to);
            return;
        }
        Animate(tb, CountShownProperty, to, MotionMath.CountUpDurationMs(shown, to, first: false), Smooth);
    }

    static void OnCountLoaded(object sender, RoutedEventArgs e)
    {
        var tb = (TextBlock)sender;
        tb.Loaded -= OnCountLoaded;
        tb.SetValue(CountPendingProperty, false);
        var to = GetCountTo(tb);
        if (double.IsNaN(to)) return;
        Animate(tb, CountShownProperty, to, MotionMath.CountUpDurationMs(0, to, first: true), Smooth, from: 0);
    }

    static void SnapCount(TextBlock tb, double v)
    {
        Stop(tb, CountShownProperty);
        tb.SetValue(CountShownProperty, v);
        WriteCount(tb);
    }

    static void WriteCount(DependencyObject d)
    {
        if (d is not TextBlock tb) return;
        double v = (double)tb.GetValue(CountShownProperty);
        if (double.IsNaN(v)) return;
        tb.Text = FormatCount(v, GetCountFormat(tb));
    }

    public static string FormatCount(double v, CountFormat format) => format switch
    {
        CountFormat.Bytes => Fmt.Bytes((long)Math.Round(v)),
        CountFormat.Percent => Math.Round(v).ToString("0", CultureInfo.CurrentCulture) + "%",
        CountFormat.Integer => Math.Round(v).ToString("0", CultureInfo.CurrentCulture),
        _ => Math.Round(v).ToString("N0", CultureInfo.CurrentCulture),
    };

    // ----- Check boxes and toggles -----

    /// <summary>Set by the CheckBox and Toggle styles: the check mark pops in, the toggle knob slides.</summary>
    public static readonly DependencyProperty CheckMotionProperty =
        DependencyProperty.RegisterAttached("CheckMotion", typeof(bool), typeof(Motion), new PropertyMetadata(false, OnCheckMotionChanged));
    public static bool GetCheckMotion(DependencyObject d) => (bool)d.GetValue(CheckMotionProperty);
    public static void SetCheckMotion(DependencyObject d, bool v) => d.SetValue(CheckMotionProperty, v);

    static readonly DependencyProperty LastCheckProperty =
        DependencyProperty.RegisterAttached("LastCheck", typeof(int), typeof(Motion), new PropertyMetadata(-1));
    static readonly DependencyProperty CheckContextProperty =
        DependencyProperty.RegisterAttached("CheckContext", typeof(object), typeof(Motion), new PropertyMetadata(null));

    static int CheckCode(bool? v) => v == true ? 1 : v == null ? 2 : 0;

    static void OnCheckMotionChanged(DependencyObject d, DependencyPropertyChangedEventArgs e)
    {
        if (d is not ToggleButton tb || e.NewValue is not true) return;
        tb.Checked += OnCheckChanged;
        tb.Unchecked += OnCheckChanged;
        tb.Indeterminate += OnCheckChanged;
        tb.Loaded += (_, _) =>
        {
            tb.SetValue(LastCheckProperty, CheckCode(tb.IsChecked));
            tb.SetValue(CheckContextProperty, tb.DataContext);
        };
    }

    static void OnCheckChanged(object sender, RoutedEventArgs e)
    {
        if (!ReferenceEquals(sender, e.OriginalSource) || sender is not ToggleButton tb) return;
        int prev = (int)tb.GetValue(LastCheckProperty);
        int now = CheckCode(tb.IsChecked);
        tb.SetValue(LastCheckProperty, now);
        bool sameItem = ReferenceEquals(tb.GetValue(CheckContextProperty), tb.DataContext);
        tb.SetValue(CheckContextProperty, tb.DataContext);
        // Only changes the user can see: not while loading, and not a recycled row showing another item.
        if (prev < 0 || prev == now || !sameItem || !tb.IsLoaded || !tb.IsVisible || !Enabled) return;
        if (tb.Template?.FindName("Knob", tb) is FrameworkElement knob) AnimateToggle(tb, knob, now == 1);
        else if (tb.Template?.FindName("Mark", tb) is FrameworkElement mark) AnimateCheck(tb, mark, prev != 0, now != 0);
    }

    static void AnimateCheck(ToggleButton tb, FrameworkElement mark, bool wasOn, bool isOn)
    {
        var fill = tb.Template.FindName("Fill", tb) as UIElement;
        var scale = OwnScale(mark);
        if (!wasOn && isOn)
        {
            if (fill != null) Animate(fill, UIElement.OpacityProperty, 1, FastMs, EaseOut, from: 0, fill: FillBehavior.Stop);
            Animate(mark, UIElement.OpacityProperty, 1, FastMs, EaseOut, from: 0, fill: FillBehavior.Stop);
            Animate(scale, ScaleTransform.ScaleXProperty, 1, StandardMs + 60, Highlight, from: 0.4, fill: FillBehavior.Stop);
            Animate(scale, ScaleTransform.ScaleYProperty, 1, StandardMs + 60, Highlight, from: 0.4, fill: FillBehavior.Stop);
        }
        else if (wasOn && !isOn)
        {
            if (fill != null) Animate(fill, UIElement.OpacityProperty, 0, FastMs, EaseOut, from: 1, fill: FillBehavior.Stop);
            Animate(mark, UIElement.OpacityProperty, 0, FastMs, EaseOut, from: 1, fill: FillBehavior.Stop);
            Animate(scale, ScaleTransform.ScaleXProperty, 0.6, FastMs, EaseOut, from: 1, fill: FillBehavior.Stop);
            Animate(scale, ScaleTransform.ScaleYProperty, 0.6, FastMs, EaseOut, from: 1, fill: FillBehavior.Stop);
        }
        else
        {
            // On <-> mixed: the glyph swaps with a small pop.
            Animate(scale, ScaleTransform.ScaleXProperty, 1, StandardMs, Highlight, from: 0.7, fill: FillBehavior.Stop);
            Animate(scale, ScaleTransform.ScaleYProperty, 1, StandardMs, Highlight, from: 0.7, fill: FillBehavior.Stop);
        }
    }

    static void AnimateToggle(ToggleButton tb, FrameworkElement knob, bool isOn)
    {
        // The knob has already jumped to its new side; slide it there from the old one (150 ms, as on the Mac).
        var track = tb.Template.FindName("Track", tb) as FrameworkElement;
        double distance = track == null ? 18 : Math.Max(0, track.ActualWidth - knob.ActualWidth - 6);
        var move = OwnTranslate(knob);
        Animate(move, TranslateTransform.XProperty, 0, 160, EaseOut, from: isOn ? -distance : distance, fill: FillBehavior.Stop);
        if (tb.Template.FindName("TrackOn", tb) is UIElement on)
            Animate(on, UIElement.OpacityProperty, isOn ? 1 : 0, 160, EaseOut, from: isOn ? 0 : 1, fill: FillBehavior.Stop);
    }

    static ScaleTransform OwnScale(FrameworkElement el)
    {
        if (el.RenderTransform is ScaleTransform { IsFrozen: false } s) return s;
        var n = new ScaleTransform();
        el.RenderTransform = n;
        el.RenderTransformOrigin = new Point(0.5, 0.5);
        return n;
    }

    static TranslateTransform OwnTranslate(FrameworkElement el)
    {
        if (el.RenderTransform is TranslateTransform { IsFrozen: false } t) return t;
        var n = new TranslateTransform();
        el.RenderTransform = n;
        return n;
    }

    // ----- Smooth progress bars -----

    /// <summary>Set by the ProgressBar style: the fill glides to each new value (Mac: .smooth(0.5)).</summary>
    public static readonly DependencyProperty SmoothProgressProperty =
        DependencyProperty.RegisterAttached("SmoothProgress", typeof(bool), typeof(Motion), new PropertyMetadata(false, OnSmoothProgressChanged));
    public static bool GetSmoothProgress(DependencyObject d) => (bool)d.GetValue(SmoothProgressProperty);
    public static void SetSmoothProgress(DependencyObject d, bool v) => d.SetValue(SmoothProgressProperty, v);

    static readonly DependencyProperty ProgressFractionProperty =
        DependencyProperty.RegisterAttached("ProgressFraction", typeof(double), typeof(Motion), new PropertyMetadata(0.0, (d, _) => UpdateFill(d as ProgressBar)));

    static double FractionOf(ProgressBar pb)
        => pb.Maximum > pb.Minimum ? MotionMath.Clamp01((pb.Value - pb.Minimum) / (pb.Maximum - pb.Minimum)) : 0;

    static void OnSmoothProgressChanged(DependencyObject d, DependencyPropertyChangedEventArgs e)
    {
        if (d is not ProgressBar pb || e.NewValue is not true) return;
        pb.ValueChanged += (_, _) =>
        {
            double to = FractionOf(pb), current = (double)pb.GetValue(ProgressFractionProperty);
            // Restarting (a big step back) jumps; going forward glides.
            bool glide = pb.IsLoaded && pb.IsVisible && to >= current - 0.05;
            Animate(pb, ProgressFractionProperty, to, glide ? 500 : 0, Smooth);
        };
        pb.SizeChanged += (_, _) => UpdateFill(pb);
        pb.Loaded += (_, _) =>
        {
            Animate(pb, ProgressFractionProperty, FractionOf(pb), 0);
            UpdateFill(pb);
        };
    }

    static void UpdateFill(ProgressBar? pb)
    {
        if (pb?.Template?.FindName("Fill", pb) is not FrameworkElement fill) return;
        double track = pb.Template.FindName("PART_Track", pb) is FrameworkElement t ? t.ActualWidth : pb.ActualWidth;
        double f = (double)pb.GetValue(ProgressFractionProperty);
        fill.Width = f <= 0.0005 || track <= 0 ? 0 : Math.Max(Math.Min(6, track), f * track);
    }
}
