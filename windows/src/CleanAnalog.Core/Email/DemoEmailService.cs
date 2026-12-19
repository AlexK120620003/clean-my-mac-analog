namespace CleanAnalog.Core.Email;

/// <summary>A made-up Gmail mailbox for demo mode and screenshots. Actions change it in memory only.</summary>
public sealed class DemoEmailService : IEmailService
{
    public const string Account = "demo.user@gmail.com";
    readonly object _lock = new();
    readonly Dictionary<string, EmailMessage> _messages;
    readonly Dictionary<string, string> _drafts;
    readonly TimeSpan _step;

    public DemoEmailService(DateTimeOffset? now = null, TimeSpan? step = null)
    {
        (_messages, _drafts) = Build(now ?? DateTimeOffset.Now);
        _step = step ?? TimeSpan.FromMilliseconds(180);
    }

    /// <summary>Unsubscribe POSTs the demo "sent" (none leave the PC).</summary>
    public List<Uri> OneClickPosts { get; } = [];

    public async Task<EmailSnapshot> ScanAsync(EmailSnapshot? previous, int limit, IProgress<EmailScanProgress>? progress, CancellationToken ct)
    {
        progress?.Report(new EmailScanProgress(EmailScanStage.Connecting));
        await Task.Delay(_step, ct);
        Dictionary<string, EmailMessage> all;
        Dictionary<string, string> drafts;
        lock (_lock) { all = new(_messages); drafts = new(_drafts); }
        var ids = all.Keys.OrderBy(k => k, StringComparer.Ordinal).ToList();
        progress?.Report(new EmailScanProgress(EmailScanStage.Listing, Found: ids.Count));
        var snapshot = new EmailSnapshot { Account = Account, DraftIds = drafts, Unsubscribed = previous != null ? new(previous.Unsubscribed) : [] };
        const int steps = 6;
        for (int step = 1; step <= steps; step++)
        {
            await Task.Delay(_step, ct);
            foreach (var id in ids.Take(ids.Count * step / steps)) snapshot.Messages[id] = all[id];
            progress?.Report(new EmailScanProgress(EmailScanStage.Fetching, Done: snapshot.Messages.Count, Total: ids.Count, Snapshot: snapshot.Copy()));
        }
        snapshot.HistoryId = "demo";
        snapshot.UpdatedAt = DateTimeOffset.Now;
        return snapshot;
    }

    void Update(IEnumerable<string> ids, Func<HashSet<string>, HashSet<string>> change)
    {
        lock (_lock)
            foreach (var id in ids)
                if (_messages.TryGetValue(id, out var m)) _messages[id] = m.WithLabels(change([.. m.LabelIds]));
    }

    public Task ArchiveAsync(IReadOnlyList<string> ids, CancellationToken ct) { Update(ids, l => { l.Remove(GmailLabel.Inbox); return l; }); return Task.CompletedTask; }
    public Task MoveToInboxAsync(IReadOnlyList<string> ids, CancellationToken ct) { Update(ids, l => { l.Add(GmailLabel.Inbox); return l; }); return Task.CompletedTask; }
    public Task TrashAsync(IReadOnlyList<string> ids, CancellationToken ct) { Update(ids, l => { l.Add(GmailLabel.Trash); return l; }); return Task.CompletedTask; }
    public Task UntrashAsync(IReadOnlyList<string> ids, CancellationToken ct) { Update(ids, l => { l.Remove(GmailLabel.Trash); return l; }); return Task.CompletedTask; }

    public Task<IReadOnlyList<string>> DeleteDraftsAsync(IReadOnlyList<string> draftIds, CancellationToken ct)
    {
        lock (_lock)
        {
            var gone = draftIds.ToHashSet();
            foreach (var (message, draft) in _drafts.ToList())
                if (gone.Contains(draft)) { _messages.Remove(message); _drafts.Remove(message); }
        }
        return Task.FromResult<IReadOnlyList<string>>([]);
    }

    public async Task UnsubscribeOneClickAsync(Uri url, CancellationToken ct)
    {
        await Task.Delay(150, ct);
        lock (_lock) OneClickPosts.Add(url);
    }

    sealed record Sender(string Name, string Email, int Count, string[] Labels, UnsubscribeMethod? Unsub, double Read, long Size, double EveryDays);

    static readonly Sender[] Senders =
    [
        new("Daily Deals", "deals@news.shopmart.com", 412, [GmailLabel.Promotions], UnsubscribeMethod.OneClick, 0.02, 62_000, 1),
        new("Medium Daily Digest", "noreply@medium.com", 365, [GmailLabel.Updates], UnsubscribeMethod.OneClick, 0.08, 48_000, 1),
        new("LinkedIn", "messages-noreply@linkedin.com", 288, [GmailLabel.Social], UnsubscribeMethod.OneClick, 0.15, 55_000, 1.5),
        new("Travelzoo", "newsletter@travelzoo.com", 204, [GmailLabel.Promotions], UnsubscribeMethod.Web, 0, 81_000, 2),
        new("GitHub", "notifications@github.com", 640, [GmailLabel.Updates], UnsubscribeMethod.Web, 0.6, 14_000, 0.6),
        new("Booking.com", "email.campaign@sg.booking.com", 156, [GmailLabel.Promotions], UnsubscribeMethod.OneClick, 0.05, 95_000, 3),
        new("Facebook", "notification@facebookmail.com", 233, [GmailLabel.Social], UnsubscribeMethod.OneClick, 0.1, 40_000, 1.6),
        new("Product Hunt Daily", "hello@digest.producthunt.com", 120, [GmailLabel.Promotions], UnsubscribeMethod.OneClick, 0, 70_000, 3),
        new("Microsoft Store", "news@email.microsoft.com", 64, [GmailLabel.Promotions], UnsubscribeMethod.Web, 0.3, 180_000, 9),
        new("Rust Forum", "rust@discoursemail.com", 190, [GmailLabel.Forums], UnsubscribeMethod.Mail, 0.25, 12_000, 2),
        new("Old Navy", "oldnavy@email.oldnavy.com", 98, [GmailLabel.Promotions], UnsubscribeMethod.OneClick, 0, 110_000, 7),
        new("Bank Statements", "statements@mybank.com", 48, [GmailLabel.Updates], null, 0.9, 210_000, 30),
        new("Nextdoor", "no-reply@rs.email.nextdoor.com", 87, [GmailLabel.Social], UnsubscribeMethod.OneClick, 0, 38_000, 5),
        new("Udemy", "udemy@email.udemy.com", 76, [GmailLabel.Promotions], UnsubscribeMethod.Web, 0, 90_000, 6),
        new("Anna Kovalenko", "anna.k@gmail.com", 42, [], null, 1, 30_000, 12),
        new("Figma", "announcements@figma.com", 36, [GmailLabel.Updates], UnsubscribeMethod.OneClick, 0.2, 75_000, 14),
        new("Lucky Prize Center", "winner@prize-center.biz", 58, [GmailLabel.Spam], null, 0, 22_000, 3),
        new("Crypto Signals", "alerts@cryptosig.xyz", 31, [GmailLabel.Spam], null, 0, 18_000, 4),
        new("Photo Studio", "orders@photostudio.ie", 9, [], null, 1, 14_000_000, 40),
    ];

    static (Dictionary<string, EmailMessage>, Dictionary<string, string>) Build(DateTimeOffset now)
    {
        var result = new Dictionary<string, EmailMessage>();
        var drafts = new Dictionary<string, string>();
        var rng = new SplitMix(42);
        string[] subjects = ["Your weekly picks", "Last chance: 40% off", "New sign-in to your account", "Top stories for you",
            "Invoice for November", "Don't miss out", "Re: project update", "Photos from the shoot"];
        for (int s = 0; s < Senders.Length; s++)
        {
            var sender = Senders[s];
            for (int i = 0; i < sender.Count; i++)
            {
                var id = $"demo{s:00}{i:00000}";
                var labels = new HashSet<string>(sender.Labels);
                bool spam = labels.Contains(GmailLabel.Spam);
                if (!spam && (rng.Next() % 1000) / 1000.0 >= sender.Read) labels.Add(GmailLabel.Unread);
                if (!spam && (i < 120 || rng.Next() % 3 == 0)) labels.Add(GmailLabel.Inbox);
                if (spam) labels.Add(GmailLabel.Unread);
                var age = i * sender.EveryDays * 86_400 + (rng.Next() % 40_000);
                var domain = EmailAddressParser.Domain(sender.Email);
                string? header = sender.Unsub switch
                {
                    UnsubscribeMethod.OneClick or UnsubscribeMethod.Web => $"<https://{domain}/unsubscribe?u={s}>",
                    UnsubscribeMethod.Mail => $"<mailto:leave-{s}@{domain}>",
                    _ => null,
                };
                result[id] = new EmailMessage
                {
                    Id = id, ThreadId = id, SenderName = sender.Name, SenderEmail = sender.Email,
                    Subject = subjects[(s + i) % subjects.Length], Date = now.AddSeconds(-age),
                    SizeBytes = sender.Size + (long)(rng.Next() % (ulong)Math.Max(sender.Size / 3, 1)),
                    LabelIds = labels, ListUnsubscribe = header, OneClickPost = sender.Unsub == UnsubscribeMethod.OneClick,
                };
            }
        }
        string[] draftSubjects = ["Re: dinner on Friday", "Quote request", "", "Feedback on the deck", "Resignation letter (do not send)", "Re: invoice", "Trip ideas"];
        for (int i = 0; i < draftSubjects.Length; i++)
        {
            var id = "demodraft" + i;
            result[id] = new EmailMessage
            {
                Id = id, SenderName = "Me", SenderEmail = Account, Subject = draftSubjects[i],
                Date = now.AddDays(-(i * 23 + 2)), SizeBytes = 4_000 + i * 900, LabelIds = [GmailLabel.Draft],
            };
            drafts[id] = "r-demo-" + i;
        }
        return (result, drafts);
    }

    /// <summary>Small deterministic generator, so demo data looks the same on every launch.</summary>
    struct SplitMix(ulong seed)
    {
        ulong _state = seed;
        public ulong Next()
        {
            unchecked
            {
                _state += 0x9E3779B97F4A7C15;
                var z = _state;
                z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9;
                z = (z ^ (z >> 27)) * 0x94D049BB133111EB;
                return z ^ (z >> 31);
            }
        }
    }
}
