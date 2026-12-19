using System.Text.Json.Serialization;

namespace CleanAnalog.Core.Email;

/// <summary>Gmail system label IDs.</summary>
public static class GmailLabel
{
    public const string Inbox = "INBOX";
    public const string Unread = "UNREAD";
    public const string Spam = "SPAM";
    public const string Trash = "TRASH";
    public const string Draft = "DRAFT";
    public const string Sent = "SENT";
    public const string Starred = "STARRED";
    public const string Important = "IMPORTANT";
    public const string Promotions = "CATEGORY_PROMOTIONS";
    public const string Social = "CATEGORY_SOCIAL";
    public const string Updates = "CATEGORY_UPDATES";
    public const string Forums = "CATEGORY_FORUMS";
}

/// <summary>
/// Metadata of one Gmail message: what Email Cleanup needs to group and act on it.
/// Bodies and attachments are never fetched (Gmail <c>format=metadata</c>).
/// </summary>
public sealed class EmailMessage
{
    public required string Id { get; init; }
    public string ThreadId { get; init; } = "";
    public string SenderName { get; init; } = "";
    /// <summary>Lowercased address from the From header. Empty when missing or unreadable.</summary>
    public string SenderEmail { get; init; } = "";
    public string Subject { get; init; } = "";
    public DateTimeOffset Date { get; init; }
    /// <summary>Gmail's size estimate in bytes (headers, body and attachments).</summary>
    public long SizeBytes { get; init; }
    /// <summary>Replaced, never mutated in place, so readers on other threads see a whole set.</summary>
    public HashSet<string> LabelIds { get; set; } = [];
    /// <summary>Raw List-Unsubscribe header, null when absent.</summary>
    public string? ListUnsubscribe { get; init; }
    /// <summary>True when List-Unsubscribe-Post: List-Unsubscribe=One-Click is present (RFC 8058).</summary>
    public bool OneClickPost { get; init; }

    [JsonIgnore] public bool IsUnread => LabelIds.Contains(GmailLabel.Unread);
    [JsonIgnore] public bool IsInInbox => LabelIds.Contains(GmailLabel.Inbox);
    [JsonIgnore] public bool IsSpam => LabelIds.Contains(GmailLabel.Spam);
    [JsonIgnore] public bool IsDraft => LabelIds.Contains(GmailLabel.Draft);
    [JsonIgnore] public bool IsSent => LabelIds.Contains(GmailLabel.Sent);
    [JsonIgnore] public bool IsStarred => LabelIds.Contains(GmailLabel.Starred);
    [JsonIgnore] public bool IsTrashed => LabelIds.Contains(GmailLabel.Trash);

    [JsonIgnore]
    public UnsubscribeOptions? Unsubscribe
    {
        get
        {
            if (ListUnsubscribe == null) return null;
            var o = UnsubscribeOptions.Parse(ListUnsubscribe, OneClickPost);
            return o.IsEmpty ? null : o;
        }
    }

    /// <summary>A copy with a new label set.</summary>
    public EmailMessage WithLabels(IEnumerable<string> labels) => new()
    {
        Id = Id, ThreadId = ThreadId, SenderName = SenderName, SenderEmail = SenderEmail, Subject = Subject, Date = Date,
        SizeBytes = SizeBytes, LabelIds = [.. labels], ListUnsubscribe = ListUnsubscribe, OneClickPost = OneClickPost,
    };
}

public enum UnsubscribeMethod { OneClick, Web, Mail }

/// <summary>
/// How a sender can be unsubscribed from, read from List-Unsubscribe (RFC 2369) and
/// List-Unsubscribe-Post (RFC 8058).
/// </summary>
public sealed record UnsubscribeOptions
{
    /// <summary>HTTP(S) links in header order.</summary>
    public IReadOnlyList<Uri> WebUrls { get; init; } = [];
    public IReadOnlyList<Uri> MailtoUrls { get; init; } = [];
    /// <summary>The sender accepts a one-click POST to the first link, which is HTTPS.</summary>
    public bool OneClick { get; init; }

    public bool IsEmpty => WebUrls.Count == 0 && MailtoUrls.Count == 0;
    public Uri? OneClickUrl => OneClick ? WebUrls[0] : null;

    public UnsubscribeMethod Method => OneClick ? UnsubscribeMethod.OneClick : WebUrls.Count > 0 ? UnsubscribeMethod.Web : UnsubscribeMethod.Mail;

    /// <summary>
    /// Parses "&lt;https://…&gt;, &lt;mailto:…&gt;". Plain http links are kept for the browser but never used
    /// for one-click: RFC 8058 requires HTTPS for the POST.
    /// </summary>
    public static UnsubscribeOptions Parse(string header, bool oneClickPost)
    {
        var web = new List<Uri>();
        var mail = new List<Uri>();
        bool secureFirst = false;
        foreach (var entry in Bracketed(header))
        {
            if (!Uri.TryCreate(entry, UriKind.Absolute, out var uri)) continue;
            switch (uri.Scheme.ToLowerInvariant())
            {
                case "https":
                    web.Add(uri);
                    if (web.Count == 1) secureFirst = true;
                    break;
                case "http":
                    web.Add(uri);
                    break;
                case "mailto":
                    mail.Add(uri);
                    break;
            }
        }
        return new UnsubscribeOptions { WebUrls = web, MailtoUrls = mail, OneClick = oneClickPost && secureFirst && web.Count > 0 };
    }

    /// <summary>Angle-bracketed entries, with whitespace and header folding removed.</summary>
    internal static List<string> Bracketed(string header)
    {
        var result = new List<string>();
        System.Text.StringBuilder? current = null;
        foreach (var ch in header)
        {
            if (ch == '<') current = new System.Text.StringBuilder();
            else if (ch == '>')
            {
                if (current != null) result.Add(current.ToString());
                current = null;
            }
            else if (current != null && !char.IsWhiteSpace(ch)) current.Append(ch);
        }
        return result;
    }
}

/// <summary>Parses From header values such as <c>"Shop, Inc." &lt;news@shop.com&gt;</c> or <c>news@shop.com (Shop)</c>.</summary>
public static class EmailAddressParser
{
    public static (string Name, string Email) Parse(string value)
    {
        var t = value.Trim();
        int open = t.LastIndexOf('<'), close = t.LastIndexOf('>');
        if (open >= 0 && close > open)
        {
            var email = t[(open + 1)..close].Trim().ToLowerInvariant();
            var name = t[..open].Trim();
            if (name.Length >= 2 && name.StartsWith('"') && name.EndsWith('"')) name = name[1..^1];
            name = name.Replace("\\\"", "\"");
            return (name.Length == 0 ? email : name, email);
        }
        int paren = t.IndexOf('(');
        if (paren >= 0 && t.EndsWith(')'))
        {
            var email = t[..paren].Trim().ToLowerInvariant();
            var name = t[(paren + 1)..^1];
            return (name.Length == 0 ? email : name, email);
        }
        var plain = t.ToLowerInvariant();
        return (plain, plain.Contains('@') ? plain : "");
    }

    /// <summary>news@mail.shop.com → shop.com (shop.co.uk keeps three parts). Display only.</summary>
    public static string Domain(string email)
    {
        int at = email.LastIndexOf('@');
        if (at < 0) return email;
        var host = email[(at + 1)..].Split('.', StringSplitOptions.RemoveEmptyEntries);
        if (host.Length <= 2) return string.Join('.', host);
        var second = host[^2];
        if (second.Length <= 3 && second is "co" or "com" or "org" or "net" or "ac" or "gov")
            return string.Join('.', host[^3..]);
        return string.Join('.', host[^2..]);
    }
}

/// <summary>A connected mailbox's local copy of metadata. Lets a rescan fetch only what changed.</summary>
public sealed class EmailSnapshot
{
    public required string Account { get; init; }
    public Dictionary<string, EmailMessage> Messages { get; set; } = [];
    /// <summary>Draft ID for each draft message ID (drafts are deleted by draft ID).</summary>
    public Dictionary<string, string> DraftIds { get; set; } = [];
    /// <summary>Gmail history ID at the start of the last finished listing; null until one finished.</summary>
    public string? HistoryId { get; set; }
    public DateTimeOffset UpdatedAt { get; set; } = DateTimeOffset.MinValue;
    /// <summary>Senders unsubscribed from here, so the list can say so.</summary>
    public Dictionary<string, DateTimeOffset> Unsubscribed { get; set; } = [];
    /// <summary>The listing stopped at the message limit: the oldest mail was not read.</summary>
    public bool Truncated { get; set; }

    [JsonIgnore] public long TotalBytes => Messages.Values.Sum(m => m.SizeBytes);

    /// <summary>A copy whose dictionaries can change without touching this one (messages are shared).</summary>
    public EmailSnapshot Copy() => new()
    {
        Account = Account,
        Messages = new(Messages),
        DraftIds = new(DraftIds),
        HistoryId = HistoryId,
        UpdatedAt = UpdatedAt,
        Unsubscribed = new(Unsubscribed),
        Truncated = Truncated,
    };
}
