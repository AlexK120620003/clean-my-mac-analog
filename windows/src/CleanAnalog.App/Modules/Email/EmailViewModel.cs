using System.Collections.ObjectModel;
using System.IO;
using System.Net.Http;
using CleanAnalog.App.Services;
using CleanAnalog.Core.Email;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Journal;
using CleanAnalog.Core.Localization;
using CleanAnalog.Platform.Email;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace CleanAnalog.App.Modules.Email;

public enum EmailPhase { Setup, Connect, SigningIn, Empty, Scanning, Results }

public sealed partial class EmailCategoryItem(EmailCategory category, string glyph) : ObservableObject
{
    public EmailCategory Category { get; } = category;
    public string Glyph { get; } = glyph;
    public string Title => L.T(Category.Title());
    public string Summary => L.T(Category.Summary());
    [ObservableProperty] int _count;
    [ObservableProperty] long _bytes;
    [ObservableProperty] string _countText = "";
}

public sealed partial class EmailRowItem : ObservableObject
{
    readonly Action _changed;
    public EmailRowItem(EmailRow row, bool unsubscribed, Action changed)
    {
        Row = row;
        _changed = changed;
        IsUnsubscribed = unsubscribed;
        var parts = new List<string>();
        if (row.IsMessage) parts.Add(row.UnreadCount > 0 ? L.T("Unread") : L.T("Read", "email"));
        else
        {
            parts.Add(Fmt.Count(row.Count, "email"));
            parts.Add(L.F("{0}% read", Fmt.Number((long)Math.Round(row.ReadFraction * 100))));
        }
        if (row.StarredCount > 0) parts.Add(L.F("{0} starred", Fmt.Number(row.StarredCount)));
        Detail = string.Join(" · ", parts);
        UnsubscribeHint = row.Unsubscribe switch
        {
            null => "",
            { OneClickUrl: not null } => L.T("One-click unsubscribe"),
            { WebUrls.Count: > 0 } => L.T("Unsubscribe page"),
            { MailtoUrls.Count: > 0 } => L.T("Unsubscribe by email"),
            _ => "",
        };
    }

    public EmailRow Row { get; }
    public string Title => Row.Title;
    public string Subtitle => Row.Subtitle;
    public string Detail { get; }
    public long Bytes => Row.Bytes;
    public DateTimeOffset Latest => Row.Latest;
    public string UnsubscribeHint { get; }
    public bool IsUnsubscribed { get; }
    public bool CanUnsubscribe => Row.Unsubscribe != null && !IsUnsubscribed;
    public string Glyph => Row.IsMessage ? "\uE715" : "\uE77B";
    [ObservableProperty] bool _isChecked;
    partial void OnIsCheckedChanged(bool value) => _changed();
}

/// <summary>
/// Email Cleanup (spec 11): Gmail through the user's own Google OAuth client (installed-app flow:
/// PKCE + loopback redirect, system browser), refresh token protected with DPAPI. Archive, Trash
/// (Gmail's, never permanent), Unsubscribe and Delete drafts, always confirmed, following Dry run.
/// Demo data shows a made-up mailbox and touches no account.
/// </summary>
public sealed partial class EmailViewModel : ObservableObject
{
    public static EmailViewModel Shared { get; } = new();
    const string ModuleId = "email";
    const int MaxOpenedPages = 10;

    AppServices S => AppServices.Current;
    IEmailService? _service;
    GoogleAuth? _auth;
    EmailSnapshot? _snapshot;
    CancellationTokenSource? _cts;
    bool _bulk;

    EmailViewModel()
    {
        Categories =
        [
            new(EmailCategory.Subscriptions, "\uE789"), new(EmailCategory.NeverOpened, "\uE8C3"),
            new(EmailCategory.OldPromotions, "\uE8EC"), new(EmailCategory.Promotions, "\uE8EC"),
            new(EmailCategory.Social, "\uE716"), new(EmailCategory.Updates, "\uE946"), new(EmailCategory.Forums, "\uE8F2"),
            new(EmailCategory.TopSenders, "\uE77B"), new(EmailCategory.LargeEmails, "\uE7B8"), new(EmailCategory.Spam, "\uE730"),
            new(EmailCategory.Drafts, "\uE70B"),
        ];
        _selectedCategory = Categories[0];
        S.EnvironmentChanged += () => Ui.Post(Reset);
        S.SettingsChanged += () => Ui.Post(() => OnPropertyChanged(nameof(DryRunNote)));
        Reset();
    }

    // ----- state -----
    public ObservableCollection<EmailCategoryItem> Categories { get; }
    public ObservableCollection<EmailRowItem> Rows { get; } = [];
    [ObservableProperty] EmailPhase _phase;
    [ObservableProperty] EmailCategoryItem? _selectedCategory;
    [ObservableProperty] string _filter = "";
    [ObservableProperty] string _account = "";
    [ObservableProperty] string _statusText = "";
    [ObservableProperty] string _progressText = "";
    [ObservableProperty] double _progressValue;
    [ObservableProperty] bool _progressIndeterminate = true;
    [ObservableProperty] string _banner = "";
    [ObservableProperty] bool _bannerIsReconnect;
    [ObservableProperty] string _summaryText = "";
    [ObservableProperty] string _selectionText = L.T("Nothing selected");
    [ObservableProperty] int _selectedCount;
    [ObservableProperty] bool _canUnsubscribeSelection;
    [ObservableProperty] bool _isBusy;
    [ObservableProperty] string _clientIdInput = "";
    [ObservableProperty] string _clientSecretInput = "";
    [ObservableProperty] string _setupError = "";
    [ObservableProperty] bool _isDemo;

    public bool HasSelection => SelectedCount > 0;
    partial void OnSelectedCountChanged(int value) => OnPropertyChanged(nameof(HasSelection));
    public bool IsSetup => Phase == EmailPhase.Setup;
    public bool IsConnect => Phase == EmailPhase.Connect;
    public bool IsSigningIn => Phase == EmailPhase.SigningIn;
    public bool IsEmpty => Phase == EmailPhase.Empty;
    public bool IsScanning => Phase == EmailPhase.Scanning;
    public bool IsResults => Phase == EmailPhase.Results;
    public bool IsConnected => Phase is EmailPhase.Empty or EmailPhase.Scanning or EmailPhase.Results;
    public bool HasClient => _auth?.Secrets.Client != null;

    partial void OnPhaseChanged(EmailPhase value)
    {
        foreach (var n in new[] { nameof(IsSetup), nameof(IsConnect), nameof(IsSigningIn), nameof(IsEmpty), nameof(IsScanning), nameof(IsResults), nameof(IsConnected), nameof(HasClient) })
            OnPropertyChanged(n);
    }

    public bool IsDrafts => SelectedCategory?.Category == EmailCategory.Drafts;
    public bool IsSpam => SelectedCategory?.Category == EmailCategory.Spam;
    public bool ShowArchive => !IsDrafts && !IsSpam;
    public bool ShowTrash => !IsDrafts;
    public bool ShowUnsubscribe => !IsDrafts && !IsSpam && !(SelectedCategory?.Category.ListsMessages() ?? false);
    public string DryRunNote => S.Settings.DryRun
        ? L.T("Dry run is on: actions only report what they would do.")
        : L.T("Archive and Trash can be undone in Gmail. Trash is emptied by Gmail after 30 days.");
    public bool ClientLooksValid => GoogleOAuthClient.Create(ClientIdInput, ClientSecretInput).LooksValid;
    partial void OnClientIdInputChanged(string value) => OnPropertyChanged(nameof(ClientLooksValid));
    partial void OnClientSecretInputChanged(string value) => OnPropertyChanged(nameof(ClientLooksValid));

    partial void OnSelectedCategoryChanged(EmailCategoryItem? value)
    {
        Filter = "";
        OnPropertyChanged(nameof(IsDrafts)); OnPropertyChanged(nameof(IsSpam)); OnPropertyChanged(nameof(ShowArchive));
        OnPropertyChanged(nameof(ShowTrash)); OnPropertyChanged(nameof(ShowUnsubscribe));
        BuildRows();
    }

    partial void OnFilterChanged(string value) => BuildRows();

    // ----- set-up -----

    void Reset()
    {
        _cts?.Cancel();
        _snapshot = null;
        Banner = "";
        IsDemo = S.IsDemo;
        if (S.IsDemo)
        {
            _auth = null;
            _service = new DemoEmailService();
            Account = DemoEmailService.Account;
            Phase = EmailPhase.Empty;
        }
        else
        {
            var store = new ProtectedSecretStore(Path.Combine(S.DataDir, "Email", "gmail-secrets.bin"), new DpapiProtector());
            _auth = new GoogleAuth(new HttpClient { Timeout = TimeSpan.FromSeconds(30) }, store, url => ShellActions.Open(url.AbsoluteUri));
            var gmail = new GmailClient(new HttpClient { Timeout = TimeSpan.FromSeconds(60) }, _auth);
            _service = new GmailEmailService(gmail, GmailEmailService.CreateUnsubscribeClient());
            var secrets = _auth.Secrets;
            ClientIdInput = secrets.ClientId ?? "";
            ClientSecretInput = "";
            Account = secrets.Account ?? "";
            if (secrets.Client == null) Phase = EmailPhase.Setup;
            else if (!_auth.HasRefreshToken) Phase = EmailPhase.Connect;
            else
            {
                _snapshot = Account.Length > 0 ? Store().Load(Account) : null;
                Phase = _snapshot == null ? EmailPhase.Empty : EmailPhase.Results;
            }
        }
        Refresh();
    }

    EmailSnapshotStore Store() => new(S.ModuleDataDir(ModuleId));

    [RelayCommand]
    void SaveClient()
    {
        if (_auth == null) return;
        var client = GoogleOAuthClient.Create(ClientIdInput, ClientSecretInput);
        if (!client.LooksValid)
        {
            SetupError = L.T("The client ID ends with .apps.googleusercontent.com, and the secret is shown next to it in Google Cloud.");
            return;
        }
        SetupError = "";
        _auth.SaveClient(client);
        ClientSecretInput = "";
        Phase = EmailPhase.Connect;
    }

    [RelayCommand] void ChangeClient() { if (!IsDemo) { _cts?.Cancel(); Phase = EmailPhase.Setup; } }

    [RelayCommand] void OpenLink(string? url)
    {
        if (url != null && url.StartsWith("https://console.cloud.google.com/", StringComparison.Ordinal)) ShellActions.Open(url);
    }

    [RelayCommand]
    async Task ConnectAsync()
    {
        if (_auth == null) return;
        _cts?.Cancel();
        _cts = new CancellationTokenSource();
        Phase = EmailPhase.SigningIn;
        Banner = "";
        try
        {
            await _auth.SignInAsync(_cts.Token);
            Phase = EmailPhase.Empty;
            await ScanAsync();
        }
        catch (OperationCanceledException) { Phase = EmailPhase.Connect; }
        catch (GoogleAuthException ex) when (ex.Kind == GoogleAuthErrorKind.Cancelled) { Phase = EmailPhase.Connect; }
        catch (Exception ex)
        {
            Phase = EmailPhase.Connect;
            Banner = ex is GoogleAuthException or HttpRequestException ? ex.Message : L.F("Sign-in failed: {0}", ex.Message);
        }
    }

    [RelayCommand] void CancelSignIn() { _cts?.Cancel(); Phase = EmailPhase.Connect; }

    [RelayCommand]
    async Task DisconnectAsync()
    {
        if (IsDemo || _auth == null) return;
        var ok = await S.Dialogs.ConfirmAsync(new ConfirmRequest
        {
            Title = L.T("Disconnect Gmail?"),
            Message = L.T("CleanAnalog forgets the sign-in and the saved mailbox summary. Your email is not changed."),
            ConfirmText = L.T("Disconnect"),
        });
        if (!ok) return;
        _cts?.Cancel();
        if (Account.Length > 0) Store().Delete(Account);
        await _auth.SignOutAsync();
        _snapshot = null;
        Account = "";
        Phase = EmailPhase.Connect;
        Refresh();
    }

    // ----- scan -----

    [RelayCommand]
    async Task ScanAsync()
    {
        if (_service == null || Phase is EmailPhase.Setup or EmailPhase.Connect or EmailPhase.SigningIn or EmailPhase.Scanning) return;
        _cts?.Cancel();
        _cts = new CancellationTokenSource();
        var ct = _cts.Token;
        var hadResults = _snapshot != null;
        Phase = EmailPhase.Scanning;
        Banner = "";
        ProgressText = L.T("Connecting to Gmail…");
        ProgressIndeterminate = true;
        var progress = new Progress<EmailScanProgress>(p =>
        {
            ProgressText = p.Text;
            ProgressIndeterminate = p.Fraction == null;
            ProgressValue = p.Fraction ?? 0;
        });
        try
        {
            var previous = _snapshot;
            var limit = GmailEmailService.DefaultLimit;
            var snap = await Task.Run(() => _service.ScanAsync(previous, limit, progress, ct), ct);
            _snapshot = snap;
            Account = snap.Account;
            if (!IsDemo)
            {
                _auth?.SetAccount(snap.Account);
                try { Store().Save(snap); } catch { /* the summary is a cache; the next scan rebuilds it */ }
            }
            Phase = EmailPhase.Results;
        }
        catch (OperationCanceledException) { Phase = hadResults ? EmailPhase.Results : EmailPhase.Empty; }
        catch (GoogleAuthException ex) when (ex.Kind is GoogleAuthErrorKind.SignInExpired or GoogleAuthErrorKind.NotSignedIn)
        {
            Phase = EmailPhase.Connect;
            Banner = L.T("Gmail access expired or was removed. Connect again to continue.");
            BannerIsReconnect = true;
        }
        catch (Exception ex)
        {
            Phase = hadResults ? EmailPhase.Results : EmailPhase.Empty;
            Banner = ex switch
            {
                GmailException { Kind: GmailErrorKind.RateLimited } => L.T("Gmail asked CleanAnalog to slow down. Wait a minute, then scan again."),
                HttpRequestException => L.T("Could not reach Gmail. Check the internet connection and try again."),
                _ => L.F("The scan stopped: {0}", ex.Message),
            };
            BannerIsReconnect = false;
        }
        Refresh();
    }

    [RelayCommand] void Cancel() => _cts?.Cancel();

    // ----- lists -----

    void Refresh()
    {
        var messages = _snapshot?.Messages.Values.ToList() ?? [];
        var now = DateTimeOffset.Now;
        foreach (var c in Categories)
        {
            var rows = EmailAnalysis.Rows(c.Category, messages, now);
            c.Count = rows.Count;
            c.Bytes = rows.Sum(r => r.Bytes);
            var mails = rows.Sum(r => r.Count);
            c.CountText = c.Category.ListsMessages() || rows.Count == 0 ? Fmt.Count(mails, "email") : $"{Fmt.Count(rows.Count, "sender")} · {Fmt.Number(mails)}";
        }
        if (_snapshot != null)
        {
            var sum = EmailAnalysis.Summarize(messages, now);
            SummaryText = L.F("{0} · {1} · {2}% unread", Fmt.Count(sum.Messages, "email"), Fmt.Bytes(sum.Bytes), Fmt.Number((long)Math.Round(sum.UnreadShare * 100)));
            StatusText = _snapshot.Truncated
                ? L.F("Newest {0} emails read · Updated {1}", Fmt.Number(GmailEmailService.DefaultLimit), Fmt.Ago(_snapshot.UpdatedAt))
                : L.F("Updated {0}", Fmt.Ago(_snapshot.UpdatedAt));
        }
        else { SummaryText = ""; StatusText = ""; }
        var unsubscribed = _snapshot?.Unsubscribed ?? [];
        var subs = EmailAnalysis.Rows(EmailCategory.Subscriptions, messages, now).Count(r => !unsubscribed.ContainsKey(r.SenderEmail));
        S.Badges.Set(ModuleId, subs > 0 ? subs.ToString("N0") : null);
        BuildRows();
    }

    void BuildRows()
    {
        var keep = Rows.Where(r => r.IsChecked).Select(r => r.Row.Id).ToHashSet();
        if (_snapshot == null || SelectedCategory == null) { Rows.Clear(); SelectionChanged(); return; }
        var rows = EmailAnalysis.Rows(SelectedCategory.Category, _snapshot.Messages.Values, DateTimeOffset.Now);
        var f = Filter.Trim();
        if (f.Length > 0)
            rows = rows.Where(r => r.Title.Contains(f, StringComparison.OrdinalIgnoreCase) || r.Subtitle.Contains(f, StringComparison.OrdinalIgnoreCase)
                                   || r.SenderEmail.Contains(f, StringComparison.OrdinalIgnoreCase)).ToList();
        _bulk = true;
        Rows.ReplaceWith(rows.Take(2000).Select(r => new EmailRowItem(r, _snapshot.Unsubscribed.ContainsKey(r.SenderEmail), SelectionChanged) { IsChecked = keep.Contains(r.Id) }));
        _bulk = false;
        SelectionChanged();
    }

    void SelectionChanged()
    {
        if (_bulk) return;
        var sel = Rows.Where(r => r.IsChecked).ToList();
        SelectedCount = sel.Count;
        var mails = sel.Sum(r => r.Row.Count);
        SelectionText = sel.Count == 0 ? L.T("Nothing selected")
            : SelectedCategory?.Category.ListsMessages() == true ? L.F("{0} selected · {1}", Fmt.Count(mails, "email"), Fmt.Bytes(sel.Sum(r => r.Bytes)))
            : L.F("{0} selected · {1} · {2}", Fmt.Count(sel.Count, "sender"), Fmt.Count(mails, "email"), Fmt.Bytes(sel.Sum(r => r.Bytes)));
        CanUnsubscribeSelection = sel.Any(r => r.CanUnsubscribe);
    }

    [RelayCommand] void SelectAll() { _bulk = true; foreach (var r in Rows) r.IsChecked = true; _bulk = false; SelectionChanged(); }
    [RelayCommand] void SelectNone() { _bulk = true; foreach (var r in Rows) r.IsChecked = false; _bulk = false; SelectionChanged(); }

    [RelayCommand]
    void OpenInGmail(EmailRowItem? row)
    {
        if (row == null || IsDemo) return;
        var q = row.Row.IsMessage ? "rfc822msgid:" : "from:";
        var target = row.Row.IsMessage ? row.Row.MessageIds.FirstOrDefault() : row.Row.SenderEmail;
        if (string.IsNullOrEmpty(target)) return;
        var url = row.Row.IsMessage
            ? "https://mail.google.com/mail/u/0/#all/" + Uri.EscapeDataString(target)
            : "https://mail.google.com/mail/u/0/#search/" + Uri.EscapeDataString(q + target);
        ShellActions.Open(url);
    }

    [RelayCommand] void CopySender(EmailRowItem? row) { if (row != null) ShellActions.CopyText(row.Row.SenderEmail.Length > 0 ? row.Row.SenderEmail : row.Title); }

    // ----- actions -----

    List<EmailRowItem> Selection() => Rows.Where(r => r.IsChecked).ToList();

    static IReadOnlyList<string> Ids(IEnumerable<EmailRowItem> rows) => rows.SelectMany(r => r.Row.MessageIds).Distinct().ToList();

    IReadOnlyList<string> InboxIds(IEnumerable<EmailRowItem> rows) =>
        EmailAnalysis.InboxOnly(rows.SelectMany(r => r.Row.MessageIds), id => _snapshot?.Messages.GetValueOrDefault(id));

    [RelayCommand]
    async Task ArchiveAsync()
    {
        var sel = Selection();
        var ids = InboxIds(sel);
        if (sel.Count == 0) return;
        if (ids.Count == 0) { S.Toasts.Show(L.T("These emails are already out of the Inbox.")); return; }
        var ok = await Confirm(new ConfirmRequest
        {
            Title = L.F("Archive {0}?", Fmt.Count(ids.Count, "email")),
            Message = L.T("They leave the Inbox and stay in All Mail, where search still finds them."),
            ConfirmText = L.T("Archive"),
        });
        if (!ok) return;
        await Run("Archive", sel, ids, () => _service!.ArchiveAsync(ids, CancellationToken.None),
            m => m.WithLabels(m.LabelIds.Where(l => l != GmailLabel.Inbox)),
            undo: () => _service!.MoveToInboxAsync(ids, CancellationToken.None), undoLocal: m => m.WithLabels(m.LabelIds.Append(GmailLabel.Inbox)),
            done: L.F("Archived {0}.", Fmt.Count(ids.Count, "email")));
    }

    [RelayCommand]
    async Task TrashAsync()
    {
        var sel = Selection();
        var ids = Ids(sel);
        if (ids.Count == 0) return;
        var starred = sel.Sum(r => r.Row.StarredCount);
        var notes = new List<string> { L.T("Gmail empties its Trash after 30 days. Until then you can move them back.") };
        if (starred > 0) notes.Add(L.F("{0} included.", Fmt.Count(starred, "starred email")));
        var ok = await Confirm(new ConfirmRequest
        {
            Title = L.F("Move {0} to Trash?", Fmt.Count(ids.Count, "email")),
            Message = sel.Count == 1
                ? L.F("{0} from {1}.", Fmt.Bytes(sel.Sum(r => r.Bytes)), sel[0].Title)
                : L.F("{0} from {1} senders.", Fmt.Bytes(sel.Sum(r => r.Bytes)), Fmt.Number(sel.Count)),
            Notes = notes,
            ConfirmText = L.T("Move to Trash"),
            Destructive = true,
        });
        if (!ok) return;
        await Run("Move to Trash", sel, ids, () => _service!.TrashAsync(ids, CancellationToken.None),
            m => m.WithLabels(m.LabelIds.Where(l => l != GmailLabel.Inbox).Append(GmailLabel.Trash)),
            undo: () => _service!.UntrashAsync(ids, CancellationToken.None), undoLocal: m => m.WithLabels(m.LabelIds.Where(l => l != GmailLabel.Trash)),
            done: L.F("Moved {0} to Gmail's Trash.", Fmt.Count(ids.Count, "email")));
    }

    [RelayCommand]
    async Task DeleteDraftsAsync()
    {
        var sel = Selection();
        var ids = Ids(sel);
        if (ids.Count == 0 || _snapshot == null) return;
        var drafts = ids.Select(id => _snapshot.DraftIds.GetValueOrDefault(id)).OfType<string>().ToList();
        if (drafts.Count == 0) { S.Toasts.Error(L.T("These drafts can no longer be found. Scan again.")); return; }
        var ok = await Confirm(new ConfirmRequest
        {
            Title = L.F("Delete {0}?", Fmt.Count(drafts.Count, "draft")),
            Message = L.T("Drafts are deleted for good and cannot be restored."),
            ConfirmText = L.T("Delete drafts"),
            Destructive = true,
        });
        if (!ok) return;
        if (S.Settings.DryRun) { DryRunDone("Delete drafts", sel, ids.Count); return; }
        IsBusy = true;
        try
        {
            var failed = await _service!.DeleteDraftsAsync(drafts, CancellationToken.None);
            var failedSet = failed.ToHashSet();
            foreach (var id in ids)
                if (_snapshot.DraftIds.TryGetValue(id, out var d) && !failedSet.Contains(d)) { _snapshot.Messages.Remove(id); _snapshot.DraftIds.Remove(id); }
            Journal("Delete drafts", sel, drafts.Count - failed.Count, failed.Count, dryRun: false);
            Save();
            if (failed.Count == 0) S.Toasts.Show(L.F("Deleted {0}.", Fmt.Count(drafts.Count, "draft")));
            else S.Toasts.Error(L.F("Deleted {0}, {1} could not be deleted.", Fmt.Number(drafts.Count - failed.Count), Fmt.Number(failed.Count)));
        }
        catch (Exception ex) { S.Toasts.Error(L.F("Gmail did not delete the drafts: {0}", ex.Message)); }
        finally { IsBusy = false; Refresh(); }
    }

    [RelayCommand] Task UnsubscribeAsync() => Unsubscribe(null);
    [RelayCommand] Task UnsubscribeArchiveAsync() => Unsubscribe("archive");
    [RelayCommand] Task UnsubscribeTrashAsync() => Unsubscribe("trash");

    async Task Unsubscribe(string? then)
    {
        var sel = Selection().Where(r => r.CanUnsubscribe).ToList();
        if (sel.Count == 0) { S.Toasts.Show(L.T("The selected senders offer no unsubscribe link.")); return; }
        int oneClick = sel.Count(r => r.Row.Unsubscribe!.OneClickUrl != null);
        var manual = sel.Where(r => r.Row.Unsubscribe!.OneClickUrl == null).ToList();
        var notes = new List<string>();
        if (oneClick > 0) notes.Add(L.F("{0}: CleanAnalog sends the sender's one-click unsubscribe request. Nothing from your mailbox is sent.", Fmt.Count(oneClick, "sender")));
        if (manual.Count > 0)
            notes.Add(manual.Count > MaxOpenedPages
                ? L.F("{0}: their unsubscribe page or a prepared email opens for you to finish (first {1}).", Fmt.Count(manual.Count, "sender"), MaxOpenedPages)
                : L.F("{0}: their unsubscribe page or a prepared email opens for you to finish.", Fmt.Count(manual.Count, "sender")));
        // Archiving only concerns mail still in the Inbox: count and act on those alone.
        var ids = then == "archive" ? InboxIds(sel) : Ids(sel);
        if (then == "archive")
            notes.Add(ids.Count > 0
                ? L.F("Then {0} from them in the Inbox leave the Inbox and stay in All Mail.", Fmt.Count(ids.Count, "email"))
                : L.T("None of their emails are in the Inbox, so nothing is archived."));
        if (then == "trash") notes.Add(L.F("Then {0} from them move to Gmail's Trash, emptied after 30 days.", Fmt.Count(ids.Count, "email")));
        var title = sel.Count == 1 ? L.F("Unsubscribe from {0}?", sel[0].Title) : L.F("Unsubscribe from {0} senders?", Fmt.Number(sel.Count));
        var ok = await Confirm(new ConfirmRequest
        {
            Title = title,
            Message = L.T("Senders usually stop within a few days. Emails already received stay unless you chose otherwise."),
            Notes = notes,
            ConfirmText = L.T(then switch { "archive" => "Unsubscribe and archive", "trash" => "Unsubscribe and move to Trash", _ => "Unsubscribe" }),
            Destructive = then == "trash",
        });
        if (!ok) return;
        var action = then switch { "archive" => "Unsubscribe and Archive", "trash" => "Unsubscribe and Move to Trash", _ => "Unsubscribe" };
        if (S.Settings.DryRun) { DryRunDone(action, sel, then == null ? 0 : ids.Count); return; }

        IsBusy = true;
        int done = 0, failed = 0, opened = 0;
        try
        {
            foreach (var r in sel)
            {
                var u = r.Row.Unsubscribe!;
                try
                {
                    if (u.OneClickUrl is { } url) { await _service!.UnsubscribeOneClickAsync(url, CancellationToken.None); done++; }
                    else if (opened < MaxOpenedPages && (u.WebUrls.FirstOrDefault(w => w.Scheme is "https" or "http") ?? u.MailtoUrls.FirstOrDefault(m => m.Scheme == "mailto")) is { } link)
                    {
                        // Demo senders carry real sites and addresses: never open them from demo data.
                        if (!IsDemo) ShellActions.Open(link.AbsoluteUri);
                        opened++; done++;
                    }
                    else continue;
                    _snapshot!.Unsubscribed[r.Row.SenderEmail] = DateTimeOffset.Now;
                }
                catch { failed++; }
            }
            if (then != null && ids.Count > 0)
            {
                if (then == "archive") { await _service!.ArchiveAsync(ids, CancellationToken.None); Apply(ids, m => m.WithLabels(m.LabelIds.Where(l => l != GmailLabel.Inbox))); }
                else { await _service!.TrashAsync(ids, CancellationToken.None); Apply(ids, m => m.WithLabels(m.LabelIds.Where(l => l != GmailLabel.Inbox).Append(GmailLabel.Trash))); }
            }
            Journal(action, sel, done + (then == null ? 0 : ids.Count), failed, dryRun: false);
            Save();
            var text = failed == 0
                ? L.F("Unsubscribed from {0}.", Fmt.Count(done, "sender"))
                : L.F("Unsubscribed from {0}, {1} did not answer. Try their unsubscribe page.", Fmt.Number(done), Fmt.Number(failed));
            if (opened > 0) text += " " + (opened == 1 ? L.F("Finish {0} in the page that opened.", opened) : L.F("Finish {0} in the pages that opened.", opened));
            S.Toasts.Show(text);
        }
        catch (Exception ex) { S.Toasts.Error(L.F("Gmail did not finish: {0}", ex.Message)); }
        finally { IsBusy = false; Refresh(); }
    }

    async Task<bool> Confirm(ConfirmRequest request)
    {
        if (!S.Settings.DryRun) return await S.Dialogs.ConfirmAsync(request);
        return await S.Dialogs.ConfirmAsync(new ConfirmRequest
        {
            Title = request.Title, Message = request.Message,
            Notes = [.. request.Notes, L.T("Dry run is on: nothing in Gmail changes.")],
            ConfirmText = L.T("Dry run"), Destructive = false,
        });
    }

    async Task Run(string action, List<EmailRowItem> sel, IReadOnlyList<string> ids, Func<Task> remote, Func<EmailMessage, EmailMessage> local,
        Func<Task> undo, Func<EmailMessage, EmailMessage> undoLocal, string done)
    {
        if (S.Settings.DryRun) { DryRunDone(action, sel, ids.Count); return; }
        IsBusy = true;
        try
        {
            await remote();
            Apply(ids, local);
            Journal(action, sel, ids.Count, 0, dryRun: false);
            Save();
            S.Toasts.Show(done, L.T("Undo"), () => _ = UndoAsync(action, ids, undo, undoLocal));
        }
        catch (Exception ex) { S.Toasts.Error(L.F("Gmail did not finish \"{0}\": {1}", L.T(action), ex.Message)); }
        finally { IsBusy = false; Refresh(); }
    }

    async Task UndoAsync(string action, IReadOnlyList<string> ids, Func<Task> undo, Func<EmailMessage, EmailMessage> local)
    {
        try
        {
            await undo();
            Apply(ids, local);
            S.Journal.Append(new OperationRecord
            {
                Module = ModuleId, Mode = "action", Succeeded = ids.Count,
                Title = $"Gmail · Undo {action} ({En(ids.Count)})", Paths = [$"Gmail · Undo {action} · {En(ids.Count, "email")}"],
            });
            Save();
            S.Toasts.Show(L.F("Undone: {0} back where they were.", Fmt.Count(ids.Count, "email")));
        }
        catch (Exception ex) { S.Toasts.Error(L.F("Could not undo: {0}", ex.Message)); }
        Refresh();
    }

    void Apply(IReadOnlyList<string> ids, Func<EmailMessage, EmailMessage> change)
    {
        if (_snapshot == null) return;
        foreach (var id in ids)
            if (_snapshot.Messages.TryGetValue(id, out var m)) _snapshot.Messages[id] = change(m);
    }

    void Save()
    {
        if (IsDemo || _snapshot == null) return;
        try { Store().Save(_snapshot); } catch { }
    }

    void DryRunDone(string action, List<EmailRowItem> sel, int emails)
    {
        Journal(action, sel, emails == 0 ? sel.Count : emails, 0, dryRun: true);
        var what = emails > 0 ? Fmt.Count(emails, "email") : Fmt.Count(sel.Count, "sender");
        // One key per action, e.g. "Dry run: would move to trash {0}. Nothing changed."
        S.Toasts.Show(L.F($"Dry run: would {action.ToLowerInvariant()} {{0}}. Nothing changed.", what), L.T("Turn off dry run"), () => S.Navigation.Go("settings"));
    }

    /// <summary>Counts for the journal, which stays English whatever the UI language.</summary>
    static string En(long n, string? noun = null)
    {
        var num = n.ToString("N0", System.Globalization.CultureInfo.InvariantCulture);
        return noun == null ? num : $"{num} {noun}{(n == 1 ? "" : "s")}";
    }

    void Journal(string action, List<EmailRowItem> sel, int succeeded, int failed, bool dryRun)
    {
        var lines = sel.Take(500).Select(r => $"Gmail · {action} · {(r.Row.SenderEmail.Length > 0 ? r.Row.SenderEmail : r.Title)} ({En(r.Row.Count)})").ToList();
        var who = sel.Count == 1 ? sel[0].Title : En(sel.Count, "sender");
        S.Journal.Append(new OperationRecord
        {
            Module = ModuleId, Mode = "action", DryRun = dryRun, Succeeded = succeeded, Failed = failed,
            EstimatedBytes = sel.Sum(r => r.Bytes), Paths = lines,
            Title = $"Gmail · {action} · {who} ({En(sel.Sum(r => r.Row.Count))})",
        });
    }
}
