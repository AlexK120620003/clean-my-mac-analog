using System.Text.Json;
using CleanAnalog.Core.Format;
using CleanAnalog.Core.Localization;

namespace CleanAnalog.Core.Email;

public enum EmailScanStage { Connecting, Listing, Fetching }

/// <summary>Where a scan is. <see cref="Snapshot"/> carries partial results worth showing and saving.</summary>
public sealed record EmailScanProgress(EmailScanStage Stage, int Found = 0, int Done = 0, int Total = 0, EmailSnapshot? Snapshot = null)
{
    public string Text => Stage switch
    {
        EmailScanStage.Connecting => L.T("Connecting to Gmail…"),
        EmailScanStage.Listing => L.F("Listing emails… {0} found", Fmt.Number(Found)),
        _ => Total == 0 ? L.T("Up to date") : L.F("Reading headers… {0} of {1}", Fmt.Number(Done), Fmt.Number(Total)),
    };
    public double? Fraction => Stage == EmailScanStage.Fetching && Total > 0 ? (double)Done / Total : null;
}

/// <summary>Everything Email Cleanup asks of a mailbox. Live: Gmail. Demo data: <see cref="DemoEmailService"/>.</summary>
public interface IEmailService
{
    /// <summary>Brings <paramref name="previous"/> up to date (or builds a snapshot from scratch). Cancellable.</summary>
    Task<EmailSnapshot> ScanAsync(EmailSnapshot? previous, int limit, IProgress<EmailScanProgress>? progress, CancellationToken ct);
    Task ArchiveAsync(IReadOnlyList<string> ids, CancellationToken ct);
    Task MoveToInboxAsync(IReadOnlyList<string> ids, CancellationToken ct);
    /// <summary>Gmail's Trash (emptied by Gmail after 30 days). Never a permanent delete.</summary>
    Task TrashAsync(IReadOnlyList<string> ids, CancellationToken ct);
    Task UntrashAsync(IReadOnlyList<string> ids, CancellationToken ct);
    /// <summary>Permanent. Returns the draft IDs that could not be deleted.</summary>
    Task<IReadOnlyList<string>> DeleteDraftsAsync(IReadOnlyList<string> draftIds, CancellationToken ct);
    /// <summary>RFC 8058 one-click POST, without the Gmail token or cookies, redirects not followed.</summary>
    Task UnsubscribeOneClickAsync(Uri url, CancellationToken ct);
}

/// <summary>The live Gmail mailbox.</summary>
public sealed class GmailEmailService : IEmailService
{
    /// <summary>Newest messages read per scan.</summary>
    public const int DefaultLimit = 25_000;
    public const int StartBatch = 20;
    public const int MinBatch = 5;
    /// <summary>A message rate limited this many times counts as unreadable, so the scan always ends.</summary>
    public const int MaxAttempts = 8;

    readonly GmailClient _client;
    readonly HttpClient _web;
    readonly double _pace;
    readonly double _retryPause;
    readonly Func<TimeSpan, CancellationToken, Task> _delay;

    /// <param name="web">Plain client for unsubscribe POSTs: no Gmail token, no cookies, no redirects.</param>
    /// <param name="pace">Seconds a batch of 50 must take at least (250 quota units per second).</param>
    public GmailEmailService(GmailClient client, HttpClient web, double pace = 1.0, double retryPause = 1.0,
        Func<TimeSpan, CancellationToken, Task>? delay = null)
    {
        _client = client; _web = web; _pace = pace; _retryPause = retryPause; _delay = delay ?? Task.Delay;
    }

    /// <summary>An HttpClient fit for one-click unsubscribe: no cookies, redirects not followed.</summary>
    public static HttpClient CreateUnsubscribeClient() =>
        new(new HttpClientHandler { AllowAutoRedirect = false, UseCookies = false }) { Timeout = TimeSpan.FromSeconds(20) };

    public async Task<EmailSnapshot> ScanAsync(EmailSnapshot? previous, int limit, IProgress<EmailScanProgress>? progress, CancellationToken ct)
    {
        progress?.Report(new EmailScanProgress(EmailScanStage.Connecting));
        var profile = await _client.ProfileAsync(ct);
        var snapshot = previous != null && previous.Account == profile.Email ? previous.Copy() : new EmailSnapshot { Account = profile.Email };
        List<string> toFetch = [];
        bool synced = false;
        if (snapshot.HistoryId is { Length: > 0 } since && !snapshot.Truncated)
        {
            try
            {
                toFetch = await ApplyHistoryAsync(since, snapshot, ct);
                synced = true;
            }
            catch (GmailException e) when (e.Kind == GmailErrorKind.HistoryExpired) { }
        }
        if (!synced) toFetch = await FullListingAsync(snapshot, limit, progress, ct);
        snapshot.DraftIds = await _client.ListDraftsAsync(ct);
        // The history point is taken before listing: changes made during the scan come in next time.
        snapshot.HistoryId = null;
        await FetchAsync(toFetch, snapshot, progress, ct);
        snapshot.HistoryId = profile.HistoryId;
        snapshot.UpdatedAt = DateTimeOffset.Now;
        return snapshot;
    }

    async Task<List<string>> ApplyHistoryAsync(string since, EmailSnapshot snapshot, CancellationToken ct)
    {
        string? token = null;
        var fetch = new HashSet<string>();
        do
        {
            ct.ThrowIfCancellationRequested();
            var page = await _client.HistoryAsync(since, token, ct);
            foreach (var id in page.Deleted) { snapshot.Messages.Remove(id); fetch.Remove(id); }
            foreach (var (id, labels) in page.Added)
                if (!labels.Contains(GmailLabel.Trash) && !snapshot.Messages.ContainsKey(id)) fetch.Add(id);
            foreach (var (id, labels) in page.Labels)
            {
                if (labels.Contains(GmailLabel.Trash)) { snapshot.Messages.Remove(id); fetch.Remove(id); }
                else if (snapshot.Messages.TryGetValue(id, out var m)) snapshot.Messages[id] = m.WithLabels(labels);
                else if (!page.Added.ContainsKey(id) && labels.Count > 0) fetch.Add(id); // back from Trash, or older than the limit
            }
            token = page.NextPageToken;
        } while (token != null);
        return fetch.ToList();
    }

    async Task<List<string>> FullListingAsync(EmailSnapshot snapshot, int limit, IProgress<EmailScanProgress>? progress, CancellationToken ct)
    {
        var ids = new List<string>();
        var seen = new HashSet<string>();
        bool truncated = false;
        foreach (var label in new string?[] { null, GmailLabel.Spam })
        {
            string? token = null;
            do
            {
                ct.ThrowIfCancellationRequested();
                var page = await _client.ListMessageIdsAsync(label, token, ct);
                foreach (var id in page.Ids) if (seen.Add(id)) ids.Add(id);
                token = page.NextPageToken;
                progress?.Report(new EmailScanProgress(EmailScanStage.Listing, Found: ids.Count));
                if (label == null && ids.Count >= limit)
                {
                    truncated = token != null || ids.Count > limit;
                    if (ids.Count > limit)
                    {
                        ids.RemoveRange(limit, ids.Count - limit);
                        seen = [.. ids];
                    }
                    token = null;
                }
            } while (token != null);
        }
        snapshot.Truncated = truncated;
        snapshot.Messages = snapshot.Messages.Where(kv => seen.Contains(kv.Key)).ToDictionary(kv => kv.Key, kv => kv.Value);
        return ids.Where(id => !snapshot.Messages.ContainsKey(id)).ToList();
    }

    /// <summary>
    /// Reads headers in batches that start small, halve on a rate limit and grow while clean. Gmail runs
    /// the calls of one batch in parallel, and 50 at once usually trips the per-user concurrency limit.
    /// </summary>
    async Task FetchAsync(List<string> ids, EmailSnapshot snapshot, IProgress<EmailScanProgress>? progress, CancellationToken ct)
    {
        var queue = new LinkedList<string>(ids);
        var attempts = new Dictionary<string, int>();
        int done = 0, size = StartBatch, total = ids.Count;
        double backoff = 0;
        progress?.Report(new EmailScanProgress(EmailScanStage.Fetching, Done: 0, Total: total, Snapshot: snapshot.Copy()));
        while (queue.Count > 0)
        {
            ct.ThrowIfCancellationRequested();
            var started = DateTimeOffset.UtcNow;
            var chunk = new List<string>();
            while (chunk.Count < size && queue.First != null) { chunk.Add(queue.First.Value); queue.RemoveFirst(); }
            var result = await _client.MetadataAsync(chunk, ct);
            foreach (var m in result.Messages) if (!m.IsTrashed) snapshot.Messages[m.Id] = m;
            done += result.Messages.Count + result.Missing.Count;
            var retry = new List<string>();
            foreach (var id in result.Retry)
            {
                attempts[id] = attempts.GetValueOrDefault(id) + 1;
                if (attempts[id] >= MaxAttempts) done++; else retry.Add(id);
            }
            if (retry.Count == 0)
            {
                backoff = 0;
                size = Math.Min(size + 5, GmailClient.BatchSize);
            }
            else
            {
                // Retried first, so the progress count keeps moving in order.
                for (int i = retry.Count - 1; i >= 0; i--) queue.AddFirst(retry[i]);
                size = Math.Max(size / 2, MinBatch);
                backoff = result.Messages.Count == 0 && result.Missing.Count == 0
                    ? Math.Min(Math.Max(backoff * 2, 2 * _retryPause), 16 * _retryPause)
                    : _retryPause;
            }
            progress?.Report(new EmailScanProgress(EmailScanStage.Fetching, Done: done, Total: total, Snapshot: snapshot.Copy()));
            var minimum = _pace * chunk.Count / GmailClient.BatchSize;
            var wait = Math.Max(minimum - (DateTimeOffset.UtcNow - started).TotalSeconds, 0) + backoff;
            if (wait > 0 && queue.Count > 0) await _delay(TimeSpan.FromSeconds(wait), ct);
        }
    }

    public Task ArchiveAsync(IReadOnlyList<string> ids, CancellationToken ct) => _client.ModifyAsync(ids, null, [GmailLabel.Inbox], ct);
    public Task MoveToInboxAsync(IReadOnlyList<string> ids, CancellationToken ct) => _client.ModifyAsync(ids, [GmailLabel.Inbox], null, ct);

    public async Task TrashAsync(IReadOnlyList<string> ids, CancellationToken ct)
    {
        try { await _client.ModifyAsync(ids, [GmailLabel.Trash], null, ct); }
        catch (GmailException e) when (e.Status == 400)
        {
            // Some accounts refuse TRASH in batchModify: fall back to messages.trash.
            var failed = await _client.TrashEachAsync(ids, ct);
            if (failed.Count > 0) throw GmailException.Http(400, L.F("{0} emails could not be moved to Trash", failed.Count));
        }
    }

    public async Task UntrashAsync(IReadOnlyList<string> ids, CancellationToken ct)
    {
        var failed = await _client.UntrashEachAsync(ids, ct);
        if (failed.Count > 0) throw GmailException.Http(400, L.F("{0} emails could not be restored", failed.Count));
    }

    public async Task<IReadOnlyList<string>> DeleteDraftsAsync(IReadOnlyList<string> draftIds, CancellationToken ct) =>
        await _client.DeleteDraftsAsync(draftIds, ct);

    public Task UnsubscribeOneClickAsync(Uri url, CancellationToken ct) => PostOneClickAsync(_web, url, ct);

    /// <summary>POST "List-Unsubscribe=One-Click". A redirect counts as accepted (senders often answer 302).</summary>
    public static async Task PostOneClickAsync(HttpClient web, Uri url, CancellationToken ct)
    {
        if (url.Scheme != Uri.UriSchemeHttps) throw new InvalidOperationException("One-click unsubscribe needs an HTTPS link.");
        using var req = new HttpRequestMessage(HttpMethod.Post, url)
        {
            Content = new StringContent("List-Unsubscribe=One-Click", System.Text.Encoding.UTF8, "application/x-www-form-urlencoded"),
        };
        using var resp = await web.SendAsync(req, ct);
        var status = (int)resp.StatusCode;
        if (status is < 200 or >= 400)
            throw GmailException.Http(status, GmailClient.Message(await resp.Content.ReadAsStringAsync(ct)));
    }
}

/// <summary>Saves snapshots as JSON in %LOCALAPPDATA%\CleanAnalog\email (a per-user folder).</summary>
public sealed class EmailSnapshotStore
{
    static readonly JsonSerializerOptions Options = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase };

    public EmailSnapshotStore(string directory) { Directory = directory; }
    public string Directory { get; }

    internal string PathFor(string account)
    {
        var safe = new string(account.ToLowerInvariant().Select(c => char.IsLetterOrDigit(c) || c is '.' or '@' or '-' ? c : '_').ToArray());
        return Path.Combine(Directory, safe + ".json");
    }

    public EmailSnapshot? Load(string account)
    {
        try
        {
            var p = PathFor(account);
            return File.Exists(p) ? JsonSerializer.Deserialize<EmailSnapshot>(File.ReadAllText(p), Options) : null;
        }
        catch { return null; }
    }

    public void Save(EmailSnapshot snapshot)
    {
        System.IO.Directory.CreateDirectory(Directory);
        var target = PathFor(snapshot.Account);
        var tmp = target + ".tmp";
        File.WriteAllText(tmp, JsonSerializer.Serialize(snapshot, Options));
        File.Move(tmp, target, overwrite: true);
    }

    public void Delete(string account)
    {
        try { File.Delete(PathFor(account)); } catch { }
    }
}
