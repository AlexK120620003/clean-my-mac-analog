using System.Windows;
using System.Windows.Controls;
using CleanAnalog.App.Theme;

namespace CleanAnalog.App.Controls;

public enum PresenceKind { Toast, Dialog }

/// <summary>
/// Shows its content while <see cref="Value"/> is not null, and keeps showing the last value while it animates
/// out, so a toast or dialog can leave smoothly. The content's DataContext is the value itself
/// (bind to "Message", not "Current.Message"). For dialogs, point <see cref="Scrim"/> and
/// <see cref="Surface"/> at the dimmed backdrop and the card.
/// </summary>
public sealed class PresenceHost : ContentControl
{
    public static readonly DependencyProperty ValueProperty = DependencyProperty.Register(nameof(Value), typeof(object), typeof(PresenceHost),
        new PropertyMetadata(null, (d, e) => ((PresenceHost)d).OnValueChanged(e.OldValue, e.NewValue)));
    public static readonly DependencyProperty KindProperty = DependencyProperty.Register(nameof(Kind), typeof(PresenceKind), typeof(PresenceHost),
        new PropertyMetadata(PresenceKind.Toast));
    public static readonly DependencyProperty SurfaceProperty = DependencyProperty.Register(nameof(Surface), typeof(UIElement), typeof(PresenceHost));
    public static readonly DependencyProperty ScrimProperty = DependencyProperty.Register(nameof(Scrim), typeof(UIElement), typeof(PresenceHost));

    public object? Value { get => GetValue(ValueProperty); set => SetValue(ValueProperty, value); }
    public PresenceKind Kind { get => (PresenceKind)GetValue(KindProperty); set => SetValue(KindProperty, value); }
    public UIElement? Surface { get => (UIElement?)GetValue(SurfaceProperty); set => SetValue(SurfaceProperty, value); }
    public UIElement? Scrim { get => (UIElement?)GetValue(ScrimProperty); set => SetValue(ScrimProperty, value); }

    public PresenceHost()
    {
        Focusable = false;
        IsTabStop = false;
        Visibility = Visibility.Collapsed;
        HorizontalContentAlignment = HorizontalAlignment.Stretch;
        VerticalContentAlignment = VerticalAlignment.Stretch;
    }

    UIElement? Card => Surface ?? Content as UIElement;

    void OnValueChanged(object? old, object? now)
    {
        var child = Content as FrameworkElement;
        bool live = IsLoaded;
        if (now != null)
        {
            if (child != null) child.DataContext = now;
            bool wasHidden = Visibility != Visibility.Visible;
            Visibility = Visibility.Visible;
            IsHitTestVisible = true;
            if (Card is not { } card) return;
            if (!live) { Motion.ResetPresence(card); Motion.ResetPresence(Scrim); return; }
            if (Kind == PresenceKind.Dialog)
            {
                if (wasHidden || old == null) Motion.DialogIn(Scrim, card);
            }
            else if (wasHidden || old == null) Motion.ToastIn(card);
            else Motion.ToastBump(card);
        }
        else
        {
            IsHitTestVisible = false;
            void Hide()
            {
                if (Value != null) return;
                Visibility = Visibility.Collapsed;
                if (child != null) child.DataContext = null;
                Motion.ResetPresence(Card);
                Motion.ResetPresence(Scrim);
            }
            if (!live || Card is not { } card) { Hide(); return; }
            if (Kind == PresenceKind.Dialog) Motion.DialogOut(Scrim, card, Hide);
            else Motion.ToastOut(card, Hide);
        }
    }
}
