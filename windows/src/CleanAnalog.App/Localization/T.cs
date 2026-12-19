using System.ComponentModel;
using System.Globalization;
using System.Windows;
using System.Windows.Data;
using System.Windows.Markup;
using CleanAnalog.Core.Localization;

namespace CleanAnalog.App.Localization;

/// <summary>
/// Translated text in XAML, keyed by the English text: <c>Text="{l:T 'Move to Trash'}"</c>.
/// Quote text with commas or spaces; escape an apostrophe as <c>\'</c> ("Don\'t ask again").
/// On a dependency property it stays live: it updates when the language changes.
/// For text with values use a view-model property built with <c>L.F(...)</c> instead.
/// </summary>
[MarkupExtensionReturnType(typeof(object))]
public sealed class TExtension : MarkupExtension
{
    public TExtension() { }
    public TExtension(string text) { Text = text; }

    [ConstructorArgument("text")]
    public string Text { get; set; } = "";

    /// <summary>Optional context for words with two meanings: looks up "context|text" first (see L.T(text, context)).</summary>
    public string? Context { get; set; }

    public override object ProvideValue(IServiceProvider sp)
    {
        var target = sp.GetService(typeof(IProvideValueTarget)) as IProvideValueTarget;
        bool canBind = target?.TargetProperty is DependencyProperty
            || target?.TargetObject is Setter
            || target?.TargetObject?.GetType().FullName == "System.Windows.SharedDp"; // inside a template
        if (!canBind) return Context == null ? L.T(Text) : L.T(Text, Context);
        var binding = new Binding(nameof(LocSource.Version))
        {
            Source = LocSource.Instance,
            Mode = BindingMode.OneWay,
            Converter = TextConverter.Instance,
            ConverterParameter = Context == null ? Text : new[] { Text, Context },
        };
        return binding.ProvideValue(sp);
    }

    sealed class TextConverter : IValueConverter
    {
        public static readonly TextConverter Instance = new();
        public object Convert(object value, Type t, object p, CultureInfo c) => p is string[] { Length: 2 } a ? L.T(a[0], a[1]) : L.T(p as string ?? "");
        public object ConvertBack(object v, Type t, object p, CultureInfo c) => Binding.DoNothing;
    }
}

/// <summary>Changes <see cref="Version"/> whenever the language changes, so {l:T} bindings refresh.</summary>
public sealed class LocSource : INotifyPropertyChanged
{
    public static LocSource Instance { get; } = new();
    LocSource() { L.Changed += () => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(Version))); }
    public int Version => L.Current == AppLanguage.Russian ? 1 : 0;
    public event PropertyChangedEventHandler? PropertyChanged;
}
