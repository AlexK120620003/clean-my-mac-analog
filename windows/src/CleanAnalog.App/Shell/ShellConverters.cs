using System.Globalization;
using System.Windows;
using System.Windows.Data;

namespace CleanAnalog.App.Shell;

public static class ShellConverters
{
    public static readonly IMultiValueConverter SidebarToggleVisible = new Multi(v =>
        v[0] is true && v[1] is true ? Visibility.Visible : Visibility.Collapsed);

    public static readonly IMultiValueConverter DockSwitcherVisible = new Multi(v =>
        v[0] is true && v[1] is int n && n > 1 ? Visibility.Visible : Visibility.Collapsed);

    public static readonly IValueConverter MoreThanOne = new Single(v => v is int n && n > 1 ? Visibility.Visible : Visibility.Collapsed);

    sealed class Multi(Func<object[], object> f) : IMultiValueConverter
    {
        public object Convert(object[] values, Type t, object p, CultureInfo c) => f(values);
        public object[] ConvertBack(object v, Type[] t, object p, CultureInfo c) => [];
    }

    sealed class Single(Func<object?, object> f) : IValueConverter
    {
        public object Convert(object? value, Type t, object p, CultureInfo c) => f(value);
        public object ConvertBack(object v, Type t, object p, CultureInfo c) => Binding.DoNothing;
    }
}
