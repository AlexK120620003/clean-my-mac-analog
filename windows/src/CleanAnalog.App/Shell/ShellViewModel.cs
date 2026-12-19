using System.Collections.ObjectModel;
using System.IO;
using System.Windows;
using CleanAnalog.App.Modules.Overview;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Localization;
using CleanAnalog.Core.Settings;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace CleanAnalog.App.Shell;

public sealed partial class NavItem : ObservableObject
{
    public NavItem(ModuleDescriptor d) { Descriptor = d; }
    public ModuleDescriptor Descriptor { get; }
    public string Id => Descriptor.Id;
    public string Title => L.T(Descriptor.Title);
    public string Glyph => Descriptor.Glyph;
    [ObservableProperty] string? _badge;
    [ObservableProperty] bool _isSelected;
    public void Relocalize() => OnPropertyChanged(string.Empty);
}

public sealed partial class NavSectionItem : ObservableObject
{
    public NavSectionItem(NavSection s, IEnumerable<NavItem> items) { Section = s; Items = new(items); }
    public NavSection Section { get; }
    public string Title => L.T(Section.Title);
    public string ShortTitle => L.T(Section.ShortTitle);
    public string Glyph => Section.Glyph;
    public bool ShowHeading => Section.ShowHeading && Section.Title.Length > 0;
    public string Heading => L.T(Section.Title).ToUpper(L.Culture);
    public ObservableCollection<NavItem> Items { get; }
    [ObservableProperty] string? _badge;
    [ObservableProperty] bool _isSelected;
    public void Relocalize() => OnPropertyChanged(string.Empty);
}

/// <summary>Another fixed drive in the sidebar footer.</summary>
public sealed record FooterDrive(string Name, string FreeText, double UsedFraction);

/// <summary>Navigation state for all three styles (Sidebar, Tabs, Dock).</summary>
public sealed partial class ShellViewModel : ObservableObject
{
    readonly Dictionary<string, FrameworkElement> _views = [];
    AppServices S => AppServices.Current;

    public ShellViewModel()
    {
        var items = ModuleRegistry.All.ToDictionary(m => m.Id, m => new NavItem(m));
        Sections = new(ModuleRegistry.Sections.Select(s => new NavSectionItem(s, s.ModuleIds.Select(id => items[id]))));
        AllItems = items.Values.ToList();
        S.Navigation.PropertyChanged += (_, e) => { if (e.PropertyName == nameof(NavigationService.CurrentId)) Navigate(S.Navigation.CurrentId); };
        S.Badges.Changed += RefreshBadges;
        S.SettingsChanged += () => { NavStyle = S.Settings.Navigation; };
        S.EnvironmentChanged += () => { RebuildViews(); RefreshDisk(); };
        // New language: rebuild the screens (their texts are made when they are built) and rename the menu.
        L.Changed += () => Ui.Post(() =>
        {
            foreach (var s in Sections) { s.Relocalize(); foreach (var i in s.Items) i.Relocalize(); }
            RebuildViews();
            RefreshDisk();
        });
        _navStyle = S.Settings.Navigation;
        Navigate("overview");
        RefreshDisk();
    }

    public ObservableCollection<NavSectionItem> Sections { get; }
    public IReadOnlyList<NavItem> AllItems { get; }
    /// <summary>Sections shown as tabs / dock tiles (no "bottom" and no "tools").</summary>
    public IEnumerable<NavSectionItem> MainSections => Sections.Where(s => s.Section.Id is not ("bottom" or "tools"));

    [ObservableProperty] string _currentId = "overview";
    [ObservableProperty] FrameworkElement? _currentView;
    [ObservableProperty] NavSectionItem? _currentSection;
    [ObservableProperty] NavigationStyle _navStyle;
    [ObservableProperty] bool _sidebarCollapsed;
    [ObservableProperty] string _diskName = "";
    [ObservableProperty] string _diskFree = "";
    [ObservableProperty] double _diskUsedFraction;
    /// <summary>The other fixed drives, shown under the system drive when the footer is expanded.</summary>
    public ObservableCollection<FooterDrive> OtherDrives { get; } = [];
    [ObservableProperty] string _otherDrivesText = "";
    [ObservableProperty] bool _showOtherDrives;

    [RelayCommand]
    void ToggleOtherDrives() => ShowOtherDrives = !ShowOtherDrives;

    public bool IsSidebar => NavStyle == NavigationStyle.Sidebar;
    public bool IsTabs => NavStyle == NavigationStyle.Tabs;
    public bool IsDock => NavStyle == NavigationStyle.Dock;
    partial void OnNavStyleChanged(NavigationStyle value)
    {
        OnPropertyChanged(nameof(IsSidebar)); OnPropertyChanged(nameof(IsTabs)); OnPropertyChanged(nameof(IsDock));
    }

    /// <summary>
    /// Drops every built screen and rebuilds the current one. The old screens share their view models with the
    /// new ones, so their bindings are cut: two-way bindings left alive (segment radio buttons) could otherwise
    /// ping-pong between the old and the rebuilt view.
    /// </summary>
    void RebuildViews()
    {
        var old = _views.Values.ToList();
        _views.Clear();
        Navigate(CurrentId, force: true);
        foreach (var v in old)
            if (!ReferenceEquals(v, CurrentView)) v.DataContext = null;
    }

    [RelayCommand]
    public void Go(string id) => S.Navigation.Go(id);

    [RelayCommand]
    void GoSection(NavSectionItem section)
    {
        // Keep the current module if it is already in that section, otherwise open its first module.
        if (section.Items.Any(i => i.Id == CurrentId)) return;
        S.Navigation.Go(section.Items[0].Id);
    }

    [RelayCommand]
    void ToggleSidebar() => SidebarCollapsed = !SidebarCollapsed;

    void Navigate(string id, bool force = false)
    {
        if (!force && id == CurrentId && CurrentView != null) return;
        var d = ModuleRegistry.All.FirstOrDefault(m => m.Id == id) ?? ModuleRegistry.All[0];
        if (!_views.TryGetValue(d.Id, out var view))
        {
            try { view = d.CreateView(); }
            catch (Exception ex)
            {
                view = new System.Windows.Controls.TextBlock { Text = L.F("Could not open {0}: {1}", L.T(d.Title), ex.Message), Margin = new Thickness(28) };
            }
            _views[d.Id] = view;
        }
        CurrentId = d.Id;
        CurrentView = view;
        foreach (var i in AllItems) i.IsSelected = i.Id == d.Id;
        foreach (var s in Sections) s.IsSelected = s.Items.Any(i => i.Id == d.Id);
        CurrentSection = Sections.First(s => s.IsSelected);
        if (S.Navigation.CurrentId != d.Id) S.Navigation.Go(d.Id);
    }

    void RefreshBadges()
    {
        foreach (var i in AllItems) i.Badge = S.Badges.Get(i.Id);
        foreach (var s in Sections)
            s.Badge = s.Items.Where(i => i.Id != "email").Select(i => i.Badge).FirstOrDefault(b => !string.IsNullOrEmpty(b));
    }

    /// <summary>System drive bar plus the other fixed drives. Read off the UI thread.</summary>
    public async void RefreshDisk()
    {
        try
        {
            var drives = await Task.Run(() => AppDrives.Fixed());
            if (drives.FirstOrDefault(d => d.IsSystem) is { } sys)
            {
                DiskName = sys.Title;
                DiskFree = L.F("{0} free", Fmt.Bytes(sys.Free));
                DiskUsedFraction = sys.UsedFraction;
            }
            var others = drives.Where(d => !d.IsSystem).ToList();
            OtherDrives.ReplaceWith(others.Select(d => new FooterDrive(d.Title, L.F("{0} free", Fmt.Bytes(d.Free)), d.UsedFraction)));
            OtherDrivesText = others.Count == 0 ? "" : L.F("{0} more {1}", others.Count, L.Noun(others.Count, "drive"));
            if (others.Count == 0) ShowOtherDrives = false;
        }
        catch { }
    }
}
