using CleanAnalog.Core.Localization;

namespace CleanAnalog.Core.Email;

/// <summary>Groups of mail Email Cleanup offers for review (left column of the screen, spec 11.3).</summary>
public enum EmailCategory
{
    Subscriptions,
    NeverOpened,
    OldPromotions,
    Promotions,
    Social,
    Updates,
    Forums,
    TopSenders,
    LargeEmails,
    Spam,
    Drafts,
}

public static class EmailCategoryInfo
{
    public const long LargeThreshold = 5L * 1024 * 1024;
    public static readonly TimeSpan OldPromotionAge = TimeSpan.FromDays(182);
    public const int NeverOpenedMinimum = 3;
    public const int TopSendersLimit = 200;

    public static IReadOnlyList<EmailCategory> All { get; } = Enum.GetValues<EmailCategory>();

    public static string Title(this EmailCategory c) => c switch
    {
        EmailCategory.Subscriptions => "Subscriptions",
        EmailCategory.NeverOpened => "Never Opened",
        EmailCategory.OldPromotions => "Old Promotions",
        EmailCategory.Promotions => "Promotions",
        EmailCategory.Social => "Social",
        EmailCategory.Updates => "Updates",
        EmailCategory.Forums => "Forums",
        EmailCategory.TopSenders => "Top Senders",
        EmailCategory.LargeEmails => "Large Emails",
        EmailCategory.Spam => "Spam",
        _ => "Drafts",
    };

    public static string Summary(this EmailCategory c) => c switch
    {
        EmailCategory.Subscriptions => "Newsletters and mailing lists that carry an unsubscribe link. Unsubscribe from the ones you no longer read.",
        EmailCategory.NeverOpened => "Senders who mailed you at least three times without you opening a single email.",
        EmailCategory.OldPromotions => "Promotions older than six months. Offers this old have expired.",
        EmailCategory.Promotions => "Everything Gmail put in the Promotions tab, by sender.",
        EmailCategory.Social => "Notifications from social networks and dating, media and community sites.",
        EmailCategory.Updates => "Receipts, bills, statements and other automatic notifications.",
        EmailCategory.Forums => "Mailing lists, discussion boards and online groups.",
        EmailCategory.TopSenders => "Senders with the most emails in your mailbox.",
        EmailCategory.LargeEmails => "Emails over 5 MB, usually because of attachments. Starred emails are left out.",
        EmailCategory.Spam => "Emails already in Spam. Gmail deletes them after 30 days anyway.",
        _ => "Unsent drafts. Deleting a draft is permanent.",
    };

    /// <summary>Categories listed one email per row instead of one sender per row.</summary>
    public static bool ListsMessages(this EmailCategory c) => c is EmailCategory.LargeEmails or EmailCategory.Drafts;

    /// <summary>
    /// Does the message belong here (before grouping)? Trash never does; spam only in Spam,
    /// drafts only in Drafts; sent mail nowhere.
    /// </summary>
    public static bool Includes(this EmailCategory c, EmailMessage m, DateTimeOffset now)
    {
        if (m.IsTrashed) return false;
        if (c == EmailCategory.Spam) return m.IsSpam;
        if (c == EmailCategory.Drafts) return m.IsDraft;
        if (m.IsSpam || m.IsDraft || m.IsSent) return false;
        return c switch
        {
            EmailCategory.Subscriptions => m.Unsubscribe != null,
            EmailCategory.NeverOpened or EmailCategory.TopSenders => m.SenderEmail.Length > 0,
            EmailCategory.OldPromotions => m.LabelIds.Contains(GmailLabel.Promotions) && now - m.Date > OldPromotionAge,
            EmailCategory.Promotions => m.LabelIds.Contains(GmailLabel.Promotions),
            EmailCategory.Social => m.LabelIds.Contains(GmailLabel.Social),
            EmailCategory.Updates => m.LabelIds.Contains(GmailLabel.Updates),
            EmailCategory.Forums => m.LabelIds.Contains(GmailLabel.Forums),
            EmailCategory.LargeEmails => m.SizeBytes >= LargeThreshold && !m.IsStarred,
            _ => false,
        };
    }
}

/// <summary>One row of the review list: a sender with all their emails in a category, or one email.</summary>
public sealed record EmailRow
{
    /// <summary>"sender:&lt;email&gt;" or "message:&lt;id&gt;".</summary>
    public required string Id { get; init; }
    public required string Title { get; init; }
    public string Subtitle { get; init; } = "";
    public string SenderEmail { get; init; } = "";
    public IReadOnlyList<string> MessageIds { get; init; } = [];
    public int Count { get; init; }
    public int UnreadCount { get; init; }
    public int InboxCount { get; init; }
    public int StarredCount { get; init; }
    public long Bytes { get; init; }
    public DateTimeOffset Latest { get; init; }
    public UnsubscribeOptions? Unsubscribe { get; init; }
    public bool IsMessage { get; init; }

    public double ReadFraction => Count == 0 ? 0 : (double)(Count - UnreadCount) / Count;
}

public sealed record EmailSummary(int Messages, long Bytes, int SubscriptionSenders, double UnreadShare);

public static class EmailAnalysis
{
    /// <summary>The ids whose message is still in the Inbox (what "archive" acts on), without repeats.</summary>
    public static IReadOnlyList<string> InboxOnly(IEnumerable<string> ids, Func<string, EmailMessage?> lookup) =>
        ids.Distinct().Where(id => lookup(id)?.IsInInbox == true).ToList();

    /// <summary>Rows for a category: senders by count, large emails by size, drafts newest first.</summary>
    public static IReadOnlyList<EmailRow> Rows(EmailCategory category, IEnumerable<EmailMessage> messages, DateTimeOffset? now = null)
    {
        var at = now ?? DateTimeOffset.Now;
        var picked = messages.Where(m => category.Includes(m, at)).ToList();
        if (category.ListsMessages())
        {
            var rows = picked.Select(MessageRow);
            return category == EmailCategory.Drafts
                ? rows.OrderByDescending(r => r.Latest).ToList()
                : rows.OrderByDescending(r => r.Bytes).ToList();
        }
        var bySender = new Dictionary<string, List<EmailMessage>>();
        foreach (var m in picked)
        {
            var key = m.SenderEmail.Length == 0 ? m.SenderName.ToLowerInvariant() : m.SenderEmail;
            if (!bySender.TryGetValue(key, out var list)) bySender[key] = list = [];
            list.Add(m);
        }
        IEnumerable<EmailRow> senders = bySender.Select(kv => SenderRow(kv.Key, kv.Value));
        if (category == EmailCategory.NeverOpened)
            senders = senders.Where(r => r.Count >= EmailCategoryInfo.NeverOpenedMinimum && r.UnreadCount == r.Count);
        var sorted = senders
            .OrderByDescending(r => r.Count).ThenByDescending(r => r.Bytes).ThenByDescending(r => r.Title, StringComparer.Ordinal)
            .ToList();
        if (category == EmailCategory.TopSenders && sorted.Count > EmailCategoryInfo.TopSendersLimit)
            sorted = sorted.Take(EmailCategoryInfo.TopSendersLimit).ToList();
        return sorted;
    }

    static EmailRow SenderRow(string key, List<EmailMessage> list)
    {
        var sorted = list.OrderByDescending(m => m.Date).ToList();
        var newest = sorted[0];
        // The newest email names the sender best and carries the current unsubscribe link.
        var name = sorted.FirstOrDefault(m => m.SenderName.Length > 0 && m.SenderName != m.SenderEmail)?.SenderName ?? newest.SenderName;
        return new EmailRow
        {
            Id = "sender:" + key,
            Title = name.Length == 0 ? (key.Length == 0 ? L.T("Unknown sender") : key) : name,
            Subtitle = newest.SenderEmail,
            SenderEmail = newest.SenderEmail,
            MessageIds = sorted.Select(m => m.Id).ToList(),
            Count = list.Count,
            UnreadCount = list.Count(m => m.IsUnread),
            InboxCount = list.Count(m => m.IsInInbox),
            StarredCount = list.Count(m => m.IsStarred),
            Bytes = list.Sum(m => m.SizeBytes),
            Latest = newest.Date,
            Unsubscribe = sorted.Select(m => m.Unsubscribe).FirstOrDefault(u => u != null),
        };
    }

    static EmailRow MessageRow(EmailMessage m) => new()
    {
        Id = "message:" + m.Id,
        Title = m.Subject.Length == 0 ? L.T("(no subject)") : m.Subject,
        Subtitle = m.IsDraft ? L.T("Draft") : (m.SenderName.Length == 0 ? m.SenderEmail : m.SenderName),
        SenderEmail = m.SenderEmail,
        MessageIds = [m.Id],
        Count = 1,
        UnreadCount = m.IsUnread ? 1 : 0,
        InboxCount = m.IsInInbox ? 1 : 0,
        StarredCount = m.IsStarred ? 1 : 0,
        Bytes = m.SizeBytes,
        Latest = m.Date,
        Unsubscribe = m.Unsubscribe,
        IsMessage = true,
    };

    /// <summary>Headline numbers for the screen header.</summary>
    public static EmailSummary Summarize(IEnumerable<EmailMessage> messages, DateTimeOffset? now = null)
    {
        var at = now ?? DateTimeOffset.Now;
        var live = messages.Where(m => !m.IsTrashed).ToList();
        var subs = live.Where(m => EmailCategory.Subscriptions.Includes(m, at)).Select(m => m.SenderEmail).Distinct().Count();
        var received = live.Where(m => !m.IsSent && !m.IsDraft).ToList();
        var unread = received.Count(m => m.IsUnread);
        return new EmailSummary(live.Count, live.Sum(m => m.SizeBytes), subs, received.Count == 0 ? 0 : (double)unread / received.Count);
    }
}
