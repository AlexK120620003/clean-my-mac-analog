using System.Collections.ObjectModel;
using System.Globalization;
using System.IO;
using CleanAnalog.App.Modules.Settings;
using CleanAnalog.App.Services;
using CleanAnalog.App.Shell;
using CleanAnalog.App.Theme;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.History;
using CleanAnalog.Core.Journal;
using CleanAnalog.Core.Localization;
using CleanAnalog.Platform.History;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace CleanAnalog.App.Modules.History;

public sealed record PathEntry(string Full, string Display, bool IsFile);

public sealed record ErrorEntry(string Text);

public sealed record WeekBar(double Height, string Tip, bool HasValue);

/// <summary>One operation in the list; expands to its paths and errors.</summary>
public sealed partial class HistoryRow : ObservableObject
{
    public HistoryRow(OperationRecord r, Func<string, string> pretty, bool undone)
    {
        Record = r;
        var d = ModuleRegistry.All.FirstOrDefault(m => m.Id == r.Module);
        ModuleTitle = d != null ? L.T(d.Title) : r.Module;
        Glyph = d?.Glyph ?? Icons.Log;
        When = r.Date.ToLocalTime().ToString(L.IsRussian ? "d MMM, HH:mm" : "MMM d, HH:mm", L.Culture);
        WhenFull = r.Date.ToLocalTime().ToString(L.IsRussian ? "dddd, d MMMM yyyy, HH:mm:ss" : "dddd, MMMM d yyyy, HH:mm:ss", L.Culture);
        Summary = r.Title != null ? JournalText.Title(r.Title)
            : r.Succeeded + r.Failed + r.SkippedAdmin == 0 ? L.T("No items")
            : r.DryRun ? L.F("{0} would go", Fmt.Count(r.Succeeded, "item")) : Fmt.Count(r.Succeeded, "item");
        Items = r.Succeeded.ToString("N0", L.Culture);
        var freed = OperationHistory.FreedBytes(r);
        FreedText = !OperationHistory.CountsAsDiskSpace(r) ? "—" : freed == 0 && r.Mode == "action" ? L.T("n/a")
            // A dry run freed nothing: show what it would have freed, in a plain (not bold) style.
            : r.DryRun ? L.F("would free {0}", Fmt.Bytes(freed)) : Fmt.Bytes(freed);
        FreedNote = OperationHistory.FreedNote(r);
        Destination = OperationHistory.Destination(r);
        var status = OperationHistory.Status(r);
        StatusText = undone ? L.T("Undone") : status.Text;
        StatusBrush = undone ? "TextTertiary" : status.Kind switch
        {
            HistoryStatusKind.Failed => "RiskCaution",
            HistoryStatusKind.Skipped => "RiskReview",
            _ => "RiskSafe",
        };
        bool files = r.Module != "email" && r.Mode != "action";
        Paths = r.Paths.Take(50).Select(p => new PathEntry(p, files ? pretty(p) : p, files)).ToList();
        MoreText = r.Paths.Count > 50 ? L.F("and {0} more", (r.Paths.Count - 50).ToString("N0", L.Culture)) : "";
        Errors = r.Errors.Select(e => new ErrorEntry(L.F("Failed: {0}, {1}", files ? pretty(e.Path) : e.Path, Common.ReviewViewModel.Shown(e.Message)))).ToList();
        IsUndone = undone;
        CanUndo = OperationHistory.CanUndo(r) && !undone;
        ShowRevealBin = !r.DryRun && r.Mode == "trash" && r.Succeeded > 0 && files;
    }

    public OperationRecord Record { get; }
    public string ModuleTitle { get; }
    public string Glyph { get; }
    public string When { get; }
    public string WhenFull { get; }
    public string Summary { get; }
    public string Items { get; }
    public string FreedText { get; }
    public string FreedNote { get; }
    public string Destination { get; }
    public string StatusText { get; }
    public string StatusBrush { get; }
    public bool IsDryRun => Record.DryRun;
    public bool IsDelete => Record.Mode == "delete" && !Record.DryRun && Record.Module != "email";
    public IReadOnlyList<PathEntry> Paths { get; }
    public string MoreText { get; }
    public IReadOnlyList<ErrorEntry> Errors { get; }
    public bool NoDetails => Paths.Count == 0 && Errors.Count == 0;
    public bool IsUndone { get; }
    public bool CanUndo { get; }
    public bool ShowRevealBin { get; }
    [ObservableProperty] bool _isExpanded;
}

/// <summary>Journal titles are stored in English; this shows them in the language of the moment.</summary>
public static class JournalText
{
    static readonly System.Text.RegularExpressions.Regex UndoRestored = new(@"^Undo · restored ([\d,]+) items?$");

    public static string Title(string title)
    {
        if (!L.IsRussian || string.IsNullOrEmpty(title)) return title;
        if (Quiet(title) is { } exact) return exact;
        if (UndoRestored.Match(title) is { Success: true } m && long.TryParse(m.Groups[1].Value.Replace(",", ""), out var n))
            return L.F("Undo · restored {0}", Fmt.Count(n, "item"));
        // "Gmail · Undo archive (3)", "Scheduled cleanup · nothing safe to clean": each part on its own.
        if (title.Contains(" · "))
            return string.Join(" · ", title.Split(" · ").Select(p => Quiet(p) ?? p));
        return title;
    }

    /// <summary>The translation, or null without counting the text as missing (titles are free text).</summary>
    static string? Quiet(string text)
    {
        foreach (var ch in text) if (ch is >= '\u0400' and <= '\u04FF') return text;
        bool known = L.Missing.ContainsKey(text);
        var t = L.T(text);
        if (!ReferenceEquals(t, text) && t != text) return t;
        if (!known) L.Missing.TryRemove(text, out _);
        return null;
    }
}

public sealed record ModuleOption(string Label, string? Id)
{
    public override string ToString() => Label;
}

public sealed record ModeOption(string Label, HistoryModeFilter Value)
{
    public override string ToString() => Label;
}

/// <summary>History (spec 25): totals, filters, every operation with its paths and errors, Undo, export.</summary>
public sealed partial class HistoryViewModel : ObservableObject
{
    public static HistoryViewModel Shared { get; } = new();
    const string UndoneKey = "history.undone";

    AppServices S => AppServices.Current;
    IReadOnlyList<OperationRecord> _records = [];
    OperationJournal? _watched;
    bool _loading;

    HistoryViewModel()
    {
        DryRunChoice = new ChoiceGroup(v => { IncludeDryRuns = (bool)v; Apply(); })
            .Add("With dry runs", true).Add("Real cleanups only", false);
        DryRunChoice.Show(true);
        S.EnvironmentChanged += () => Ui.Post(Load);
        // A shared view model: rows and labels are made in the language of the moment.
        L.Changed += () => Ui.Post(() =>
        {
            DryRunChoice.Relocalize();
            var mode = SelectedMode?.Value;
            _modeOptions = null;
            OnPropertyChanged(nameof(ModeOptions));
            _loading = true;
            SelectedMode = ModeOptions.FirstOrDefault(o => o.Value == mode) ?? ModeOptions[0];
            _loading = false;
            Load();
        });
        Watch();
    }

    public ObservableCollection<HistoryRow> Rows { get; } = [];
    public ObservableCollection<ModuleOption> ModuleOptions { get; } = [];
    IReadOnlyList<ModeOption>? _modeOptions;
    public IReadOnlyList<ModeOption> ModeOptions => _modeOptions ??=
    [
        new(L.T("Every kind"), HistoryModeFilter.All), new(L.T("Recycle Bin"), HistoryModeFilter.Trash),
        new(L.T("Deleted"), HistoryModeFilter.Deleted), new(L.T("Other actions"), HistoryModeFilter.Actions),
    ];
    public ObservableCollection<WeekBar> Weeks { get; } = [];
    public ChoiceGroup DryRunChoice { get; }

    [ObservableProperty] ModuleOption? _selectedModule;
    [ObservableProperty] ModeOption? _selectedMode;
    [ObservableProperty] string _search = "";
    [ObservableProperty] string _thisMonth = "0 bytes";
    [ObservableProperty] string _allTime = "0 bytes";
    [ObservableProperty] string _dryRunNote = "";
    [ObservableProperty] string _meta = "";
    [ObservableProperty] string _shownText = "";
    [ObservableProperty] bool _isEmpty = true;
    [ObservableProperty] bool _nothingMatches;
    [ObservableProperty] bool _isBusy;
    bool IncludeDryRuns { get; set; } = true;

    partial void OnSelectedModuleChanged(ModuleOption? value) { if (!_loading) Apply(); }
    partial void OnSelectedModeChanged(ModeOption? value) { if (!_loading) Apply(); }
    partial void OnSearchChanged(string value) => Apply();

    void Watch()
    {
        if (ReferenceEquals(_watched, S.Journal)) return;
        if (_watched != null) _watched.Appended -= OnAppended;
        _watched = S.Journal;
        _watched.Appended += OnAppended;
    }

    void OnAppended(OperationRecord r) => Ui.Post(Load);

    [RelayCommand]
    public void Load()
    {
        Watch();
        if (S.IsDemo) HistoryDemo.EnsureSeeded(S);
        _records = S.Journal.ReadAll();
        _loading = true;
        var keep = SelectedModule?.Id;
        var order = ModuleRegistry.All.Select(m => m.Id).ToList();
        ModuleOptions.ReplaceWith(new[] { new ModuleOption(L.T("All modules"), null) }
            .Concat(OperationHistory.Modules(_records, order).Select(id => new ModuleOption(ModuleRegistry.All.FirstOrDefault(m => m.Id == id) is { } d ? L.T(d.Title) : id, id))));
        SelectedModule = ModuleOptions.FirstOrDefault(o => o.Id == keep) ?? ModuleOptions[0];
        SelectedMode ??= ModeOptions[0];
        _loading = false;

        // What was put back again was not freed.
        var undoneIds = Undone();
        var t = OperationHistory.Totals(_records.Where(r => !undoneIds.Contains(r.Id)));
        ThisMonth = Fmt.Bytes(t.ThisMonth);
        AllTime = Fmt.Bytes(t.AllTime);
        DryRunNote = t.DryRuns > 0 ? L.F("Dry runs would add about {0}", Fmt.Bytes(t.DryRunBytes)) : "";
        var max = Math.Max(1, t.Weekly.DefaultIfEmpty(0).Max());
        var now = DateTimeOffset.Now;
        Weeks.ReplaceWith(t.Weekly.Select((v, i) =>
        {
            var end = now.AddDays(-7 * (t.Weekly.Count - 1 - i));
            return new WeekBar(Math.Max(4, 52.0 * v / max), L.F("Week to {0}: {1}", end.ToString(L.IsRussian ? "d MMM" : "MMM d", L.Culture), Fmt.Bytes(v)), v > 0);
        }));
        int real = _records.Count(r => !r.DryRun), dry = _records.Count - real;
        Meta = _records.Count == 0 ? (S.IsDemo ? L.T("demo data") : "") :
            L.F("{0} in the log: {1} real, {2}", Fmt.Count(_records.Count, "operation"), real.ToString("N0", L.Culture), Fmt.Count(dry, "dry run")) + (S.IsDemo ? " · " + L.T("demo data") : "");
        IsEmpty = _records.Count == 0;
        Apply();
    }

    void Apply()
    {
        var undone = Undone();
        var filter = new HistoryFilter
        {
            Module = SelectedModule?.Id,
            IncludeDryRuns = IncludeDryRuns,
            Mode = SelectedMode?.Value ?? HistoryModeFilter.All,
            Text = Search,
        };
        var expanded = Rows.Where(r => r.IsExpanded).Select(r => r.Record.Id).ToHashSet();
        var list = OperationHistory.Filter(_records, filter);
        Rows.ReplaceWith(list.Take(1000).Select(r => new HistoryRow(r, S.Env.Pretty, undone.Contains(r.Id)) { IsExpanded = expanded.Contains(r.Id) }));
        ShownText = list.Count > 1000 ? L.F("Newest {0} of {1} shown", 1000.ToString("N0", L.Culture), list.Count.ToString("N0", L.Culture)) : L.F("{0} shown", list.Count.ToString("N0", L.Culture));
        NothingMatches = !IsEmpty && list.Count == 0;
    }

    HashSet<string> Undone() => (S.GetState(UndoneKey) ?? "").Split(',', StringSplitOptions.RemoveEmptyEntries).ToHashSet();

    /// <summary>Records that an operation was put back (from History or from the Undo button of a toast).</summary>
    public static void MarkUndone(string id)
    {
        var s = AppServices.Current;
        var ids = (s.GetState(UndoneKey) ?? "").Split(',', StringSplitOptions.RemoveEmptyEntries).ToList();
        ids.Add(id);
        s.SetState(UndoneKey, string.Join(',', ids.TakeLast(200)));
    }

    // ----- commands -----

    [RelayCommand] void Toggle(HistoryRow? row) { if (row != null) row.IsExpanded = !row.IsExpanded; }

    [RelayCommand]
    void RevealPath(PathEntry? p)
    {
        if (p == null || !p.IsFile) return;
        // Removed items are gone: show the closest folder that still exists.
        var target = p.Full;
        while (!File.Exists(target) && !Directory.Exists(target) && Path.GetDirectoryName(target) is { } parent) target = parent;
        ShellActions.Reveal(target);
    }

    [RelayCommand] void CopyPath(PathEntry? p) { if (p != null) ShellActions.CopyText(p.Full); }
    [RelayCommand] void CopyError(ErrorEntry? e) { if (e != null) ShellActions.CopyText(e.Text); }
    [RelayCommand] void RevealBin() => S.RecycleBin.Reveal();

    [RelayCommand]
    async Task UndoAsync(HistoryRow? row)
    {
        if (row == null || !row.CanUndo || IsBusy) return;
        var record = row.Record;
        IRecycleBinLocator locator = S.IsDemo
            ? new FolderRecycleBinLocator(Path.Combine(S.DataDir, "Demo", "RecycleBin"))
            : new WindowsRecycleBinLocator();
        IsBusy = true;
        try
        {
            var plan = await Task.Run(() => HistoryUndo.Plan(record, locator));
            if (plan.Found.Count == 0)
            {
                S.Toasts.Show(L.T("Nothing from this operation is still in the Recycle Bin. It may have been emptied or restored already."));
                return;
            }
            var notes = new List<string>();
            if (plan.Missing.Count > 0) notes.Add(L.F("{0} are no longer in the Recycle Bin, or their place is taken, and stay as they are.", Fmt.Count(plan.Missing.Count, "item")));
            var ok = await S.Dialogs.ConfirmAsync(new ConfirmRequest
            {
                Title = L.F("Put back {0}?", Fmt.Count(plan.Found.Count, "item")),
                Message = L.F("They return from the Recycle Bin to where {0} removed them on {1}.", ModuleTitleFor(record), row.When),
                Notes = notes,
                ConfirmText = L.T("Put back"),
            });
            if (!ok) return;
            var result = await Task.Run(() => S.Remover.Undo(HistoryUndo.ReportFor(record, plan.Found)));
            // Only a full restore closes the operation: with items left in the Recycle Bin, Undo stays available.
            if (result.Restored > 0 && result.NotRestored == 0) MarkUndone(record.Id);
            S.Toasts.Show(result.NotRestored == 0 ? L.F("Restored {0}.", Fmt.Count(result.Restored, "item")) : L.F("Restored {0}, {1} could not be put back.", result.Restored, result.NotRestored));
            Load();
        }
        finally { IsBusy = false; }
    }

    static string ModuleTitleFor(OperationRecord r) => ModuleRegistry.All.FirstOrDefault(m => m.Id == r.Module) is { } d ? L.T(d.Title) : r.Module;

    [RelayCommand]
    void Export()
    {
        var path = S.Dialogs.SaveFile(L.T("Export history"), "CleanAnalog-history.jsonl",
            L.T("JSON Lines") + " (*.jsonl)|*.jsonl|JSON (*.json)|*.json|" + L.T("CSV for spreadsheets") + " (*.csv)|*.csv");
        if (path == null) return;
        var filter = new HistoryFilter { Module = SelectedModule?.Id, IncludeDryRuns = IncludeDryRuns, Mode = SelectedMode?.Value ?? HistoryModeFilter.All, Text = Search };
        var list = OperationHistory.Filter(_records, filter);
        try
        {
            HistoryExport.Write(path, list);
            S.Toasts.Show(L.F("Exported {0} to {1}.", Fmt.Count(list.Count, "operation"), Path.GetFileName(path)), L.T("Show"), () => ShellActions.Reveal(path));
        }
        catch (Exception ex) { S.Toasts.Error(L.F("Could not export: {0}", ex.Message)); }
    }
}
