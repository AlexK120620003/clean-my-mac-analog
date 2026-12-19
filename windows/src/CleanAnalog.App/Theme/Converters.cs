using System.Globalization;
using System.Windows;
using System.Windows.Data;
using System.Windows.Media;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Models;

namespace CleanAnalog.App.Theme;

/// <summary>long bytes → "1.2 GB".</summary>
public sealed class BytesConverter : IValueConverter
{
    public object Convert(object value, Type t, object p, CultureInfo c) => value switch
    {
        long l => Fmt.Bytes(l),
        int i => Fmt.Bytes(i),
        double d => Fmt.Bytes((long)d),
        _ => "",
    };
    public object ConvertBack(object v, Type t, object p, CultureInfo c) => Binding.DoNothing;
}

/// <summary>DateTimeOffset? → "Today", "3 days ago".</summary>
public sealed class RelativeDateConverter : IValueConverter
{
    public object Convert(object value, Type t, object p, CultureInfo c) => value is DateTimeOffset d ? Fmt.Relative(d) : "—";
    public object ConvertBack(object v, Type t, object p, CultureInfo c) => Binding.DoNothing;
}

/// <summary>bool → Visible/Collapsed. Parameter "invert" flips it. Also accepts null/non-null and non-zero numbers.</summary>
public sealed class VisibleConverter : IValueConverter
{
    public object Convert(object value, Type t, object p, CultureInfo c)
    {
        bool v = value switch
        {
            bool b => b,
            null => false,
            int i => i != 0,
            long l => l != 0,
            string s => s.Length > 0,
            System.Collections.ICollection col => col.Count > 0,
            _ => true,
        };
        if (p as string == "invert") v = !v;
        return v ? Visibility.Visible : Visibility.Collapsed;
    }
    public object ConvertBack(object v, Type t, object p, CultureInfo c) => Binding.DoNothing;
}

public sealed class InvertBoolConverter : IValueConverter
{
    public object Convert(object value, Type t, object p, CultureInfo c) => value is bool b ? !b : value;
    public object ConvertBack(object value, Type t, object p, CultureInfo c) => value is bool b ? !b : value;
}

/// <summary>Risk → brush key. Parameter "soft" gives the tinted background.</summary>
public sealed class RiskBrushConverter : IValueConverter
{
    public object? Convert(object value, Type t, object p, CultureInfo c)
    {
        if (value is not Risk r) return null;
        var soft = p as string == "soft";
        var key = r switch
        {
            Risk.Safe => soft ? "RiskSafeSoft" : "RiskSafe",
            Risk.Review => soft ? "RiskReviewSoft" : "RiskReview",
            _ => soft ? "RiskCautionSoft" : "RiskCaution",
        };
        return Application.Current.TryFindResource(key) as Brush;
    }
    public object ConvertBack(object v, Type t, object p, CultureInfo c) => Binding.DoNothing;
}

public sealed class RiskGlyphConverter : IValueConverter
{
    public object Convert(object value, Type t, object p, CultureInfo c) => value switch
    {
        Risk.Safe => Icons.Check,
        Risk.Review => Icons.Eye,
        Risk.Caution => Icons.Warning,
        _ => "",
    };
    public object ConvertBack(object v, Type t, object p, CultureInfo c) => Binding.DoNothing;
}

public sealed class RiskLabelConverter : IValueConverter
{
    public object Convert(object value, Type t, object p, CultureInfo c) => value is Risk r ? r.Label() : "";
    public object ConvertBack(object v, Type t, object p, CultureInfo c) => Binding.DoNothing;
}

/// <summary>Icon name (from rules / registry) → Segoe Fluent glyph.</summary>
public sealed class GlyphConverter : IValueConverter
{
    public object Convert(object value, Type t, object p, CultureInfo c) => Icons.For(value as string);
    public object ConvertBack(object v, Type t, object p, CultureInfo c) => Binding.DoNothing;
}

/// <summary>Brush resource key string → brush.</summary>
public sealed class ResourceBrushConverter : IValueConverter
{
    public object? Convert(object value, Type t, object p, CultureInfo c) =>
        value is string key ? Application.Current.TryFindResource(key) as Brush : null;
    public object ConvertBack(object v, Type t, object p, CultureInfo c) => Binding.DoNothing;
}

/// <summary>Fraction 0..1 → width in pixels: binds MultiBinding (fraction, totalWidth).</summary>
public sealed class FractionWidthConverter : IMultiValueConverter
{
    public object Convert(object[] values, Type t, object p, CultureInfo c)
    {
        if (values.Length < 2 || values[0] is not double f || values[1] is not double w) return 0.0;
        return Math.Max(0, Math.Min(1, f)) * w;
    }
    public object[] ConvertBack(object v, Type[] t, object p, CultureInfo c) => [];
}
