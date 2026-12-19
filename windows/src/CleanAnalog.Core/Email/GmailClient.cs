using System.Net;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using CleanAnalog.Core.Localization;

namespace CleanAnalog.Core.Email;

/// <summary>Hands out OAuth access tokens. <paramref name="forceRefresh"/> after a 401.</summary>
public interface IAccessTokenProvider
{
    Task<string> GetAccessTokenAsync(bool forceRefresh, CancellationToken ct);
}

public enum GmailErrorKind { Unauthorized, RateLimited, HistoryExpired, Http, BadResponse }

public sealed class GmailException : Exception
{
    public GmailException(GmailErrorKind kind, string message, int status = 0) : base(message) { Kind = kind; Status = status; }
    public GmailErrorKind Kind { get; }
    public int Status { get; }

    public static GmailException Http(int status, string message) => new(GmailErrorKind.Http, L.F("Gmail answered {0}: {1}", status, message), status);
    public static GmailException Bad(string detail) => new(GmailErrorKind.BadResponse, L.F("Unexpected answer from Gmail: {0}", detail));
}

/// <summary>
/// Gmail REST API v1, only the calls Email Cleanup needs (scope gmail.modify). Plain HttpClient and
/// System.Text.Json; the token comes from <see cref="IAccessTokenProvider"/>.
/// </summary>
public sealed class GmailClient
{
    public const string ApiBase = "https://gmail.googleapis.com/gmail/v1/users/me/";
    public const string BatchUrl = "https://gmail.googleapis.com/batch/gmail/v1";
    /// <summary>Headers fetched with format=metadata. Nothing else of a message is read.</summary>
    public static readonly string[] MetadataHeaders = ["From", "Subject", "Date", "List-Unsubscribe", "List-Unsubscribe-Post"];
    /// <summary>The batch endpoint takes up to 100 calls; Google recommends 50.</summary>
    public const int BatchSize = 50;
    /// <summary>messages.batchModify takes up to 1000 IDs.</summary>
    public const int ModifyChunk = 1000;

    readonly HttpClient _http;
    readonly IAccessTokenProvider _tokens;
    readonly Func<TimeSpan, CancellationToken, Task> _delay;

    public GmailClient(HttpClient http, IAccessTokenProvider tokens, Func<TimeSpan, CancellationToken, Task>? delay = null)
    {
        _http = http; _tokens = tokens; _delay = delay ?? Task.Delay;
    }

    // ---------- plain calls ----------

    public sealed record Profile(string Email, int MessagesTotal, string HistoryId);

    public async Task<Profile> ProfileAsync(CancellationToken ct)
    {
        var json = await GetJsonAsync("profile", null, ct);
        var email = json["emailAddress"]?.GetValue<string>() ?? throw GmailException.Bad("profile without an address");
        return new Profile(email.ToLowerInvariant(), Int(json["messagesTotal"]) ?? 0, Str(json["historyId"]) ?? "");
    }

    public sealed record IdPage(IReadOnlyList<string> Ids, string? NextPageToken);

    /// <summary>One page (up to 500) of message IDs, newest first. Without a label: everything but Spam and Trash.</summary>
    public async Task<IdPage> ListMessageIdsAsync(string? labelId, string? pageToken, CancellationToken ct)
    {
        var q = new List<(string, string)> { ("maxResults", "500") };
        if (labelId != null) q.Add(("labelIds", labelId));
        if (pageToken != null) q.Add(("pageToken", pageToken));
        var json = await GetJsonAsync("messages", q, ct);
        var ids = (json["messages"] as JsonArray ?? []).Select(n => Str(n?["id"])).Where(s => s != null).Select(s => s!).ToList();
        return new IdPage(ids, Str(json["nextPageToken"]));
    }

    /// <summary>Draft ID for each draft's message ID.</summary>
    public async Task<Dictionary<string, string>> ListDraftsAsync(CancellationToken ct)
    {
        var result = new Dictionary<string, string>();
        string? token = null;
        do
        {
            var q = new List<(string, string)> { ("maxResults", "500") };
            if (token != null) q.Add(("pageToken", token));
            var json = await GetJsonAsync("drafts", q, ct);
            foreach (var d in json["drafts"] as JsonArray ?? [])
            {
                var id = Str(d?["id"]);
                var msg = Str(d?["message"]?["id"]);
                if (id != null && msg != null) result[msg] = id;
            }
            token = Str(json["nextPageToken"]);
        } while (token != null);
        return result;
    }

    public sealed class HistoryPage
    {
        public Dictionary<string, HashSet<string>> Added { get; } = [];
        public HashSet<string> Deleted { get; } = [];
        /// <summary>Current label set of messages whose labels changed (last record wins).</summary>
        public Dictionary<string, HashSet<string>> Labels { get; } = [];
        public string? NextPageToken { get; set; }
        public string? HistoryId { get; set; }
    }

    /// <summary>Changes since a history point. Throws HistoryExpired when Gmail no longer has it.</summary>
    public async Task<HistoryPage> HistoryAsync(string startHistoryId, string? pageToken, CancellationToken ct)
    {
        var q = new List<(string, string)> { ("startHistoryId", startHistoryId), ("maxResults", "500") };
        foreach (var t in new[] { "messageAdded", "messageDeleted", "labelAdded", "labelRemoved" }) q.Add(("historyTypes", t));
        if (pageToken != null) q.Add(("pageToken", pageToken));
        JsonNode json;
        try { json = await GetJsonAsync("history", q, ct); }
        catch (GmailException e) when (e.Status == 404) { throw new GmailException(GmailErrorKind.HistoryExpired, "The saved scan is too old to update."); }
        return ParseHistory(json);
    }

    internal static HistoryPage ParseHistory(JsonNode json)
    {
        var page = new HistoryPage { NextPageToken = Str(json["nextPageToken"]), HistoryId = Str(json["historyId"]) };
        static (string Id, HashSet<string>? Labels)? Message(JsonNode? entry)
        {
            var m = entry?["message"];
            var id = Str(m?["id"]);
            if (id == null) return null;
            var labels = m?["labelIds"] is JsonArray arr ? arr.Select(Str).Where(s => s != null).Select(s => s!).ToHashSet() : null;
            return (id, labels);
        }
        foreach (var record in json["history"] as JsonArray ?? [])
        {
            foreach (var e in record?["messagesAdded"] as JsonArray ?? [])
                if (Message(e) is { } m) { page.Added[m.Id] = m.Labels ?? []; page.Deleted.Remove(m.Id); }
            foreach (var e in record?["messagesDeleted"] as JsonArray ?? [])
                if (Message(e) is { } m) { page.Deleted.Add(m.Id); page.Added.Remove(m.Id); page.Labels.Remove(m.Id); }
            foreach (var key in new[] { "labelsAdded", "labelsRemoved" })
                foreach (var e in record?[key] as JsonArray ?? [])
                    if (Message(e) is { Labels: not null } m) page.Labels[m.Id] = m.Labels!;
        }
        return page;
    }

    // ---------- batched calls ----------

    public sealed class MetadataResult
    {
        public List<EmailMessage> Messages { get; } = [];
        /// <summary>Rate limited inside the batch: ask again later.</summary>
        public List<string> Retry { get; } = [];
        /// <summary>Gone (404) or unreadable.</summary>
        public List<string> Missing { get; } = [];
    }

    /// <summary>Metadata of up to <see cref="BatchSize"/> messages in one HTTP request.</summary>
    public async Task<MetadataResult> MetadataAsync(IReadOnlyList<string> ids, CancellationToken ct)
    {
        var headers = string.Join('&', MetadataHeaders.Select(h => "metadataHeaders=" + h));
        var calls = ids.Select(id => new BatchCall("GET", $"/gmail/v1/users/me/messages/{Uri.EscapeDataString(id)}?format=metadata&{headers}")).ToList();
        var answers = await BatchAsync(calls, ct);
        var result = new MetadataResult();
        for (int i = 0; i < ids.Count; i++)
        {
            var a = answers[i];
            switch (a?.Status)
            {
                case 200:
                    if (a.Json is { } j && ParseMessage(j) is { } msg) result.Messages.Add(msg); else result.Missing.Add(ids[i]);
                    break;
                case 429:
                case null:
                case 500:
                case 502:
                case 503:
                    result.Retry.Add(ids[i]);
                    break;
                case 403 when a.IsRateLimit:
                    result.Retry.Add(ids[i]);
                    break;
                default:
                    result.Missing.Add(ids[i]);
                    break;
            }
        }
        return result;
    }

    /// <summary>Adds and removes labels on up to 1000 messages per call (archive: remove INBOX; trash: add TRASH).</summary>
    public async Task ModifyAsync(IReadOnlyList<string> ids, IReadOnlyList<string>? add, IReadOnlyList<string>? remove, CancellationToken ct)
    {
        foreach (var chunk in ids.Chunk(ModifyChunk))
        {
            var body = new JsonObject
            {
                ["ids"] = new JsonArray(chunk.Select(i => (JsonNode)JsonValue.Create(i)!).ToArray()),
                ["addLabelIds"] = new JsonArray((add ?? []).Select(i => (JsonNode)JsonValue.Create(i)!).ToArray()),
                ["removeLabelIds"] = new JsonArray((remove ?? []).Select(i => (JsonNode)JsonValue.Create(i)!).ToArray()),
            };
            await CallAsync(HttpMethod.Post, ApiBase + "messages/batchModify", Encoding.UTF8.GetBytes(body.ToJsonString()), "application/json", ct);
        }
    }

    /// <summary>messages.trash one by one in batches. Fallback when batchModify refuses TRASH.</summary>
    public Task<List<string>> TrashEachAsync(IReadOnlyList<string> ids, CancellationToken ct) =>
        PerEachAsync(ids, id => new BatchCall("POST", $"/gmail/v1/users/me/messages/{Uri.EscapeDataString(id)}/trash"), ct);

    public Task<List<string>> UntrashEachAsync(IReadOnlyList<string> ids, CancellationToken ct) =>
        PerEachAsync(ids, id => new BatchCall("POST", $"/gmail/v1/users/me/messages/{Uri.EscapeDataString(id)}/untrash"), ct);

    /// <summary>Permanently deletes drafts. Returns the draft IDs that failed.</summary>
    public Task<List<string>> DeleteDraftsAsync(IReadOnlyList<string> draftIds, CancellationToken ct) =>
        PerEachAsync(draftIds, id => new BatchCall("DELETE", $"/gmail/v1/users/me/drafts/{Uri.EscapeDataString(id)}"), ct);

    async Task<List<string>> PerEachAsync(IReadOnlyList<string> ids, Func<string, BatchCall> make, CancellationToken ct)
    {
        var failed = new List<string>();
        foreach (var chunk in ids.Chunk(BatchSize))
        {
            var answers = await BatchAsync(chunk.Select(make).ToList(), ct);
            for (int i = 0; i < chunk.Length; i++)
                if (answers[i] is not { Status: >= 200 and < 300 }) failed.Add(chunk[i]);
        }
        return failed;
    }

    public sealed record BatchCall(string Method, string Path, byte[]? Body = null);

    public sealed record BatchAnswer(int Status, string Body)
    {
        public JsonNode? Json { get { try { return JsonNode.Parse(Body); } catch { return null; } } }
        public bool IsRateLimit => Body.Contains("rateLimitExceeded") || Body.Contains("userRateLimitExceeded") || Body.Contains("RESOURCE_EXHAUSTED");
    }

    /// <summary>One multipart/mixed request with several API calls. Answers in call order (null when missing).</summary>
    public async Task<IReadOnlyList<BatchAnswer?>> BatchAsync(IReadOnlyList<BatchCall> calls, CancellationToken ct)
    {
        if (calls.Count == 0) return [];
        var boundary = "batch_cleananalog_" + Guid.NewGuid().ToString("N");
        var body = BatchBody(calls, boundary);
        var (data, contentType) = await CallAsync(HttpMethod.Post, BatchUrl, body, $"multipart/mixed; boundary={boundary}", ct);
        var responseBoundary = contentType == null ? null : Boundary(contentType);
        if (responseBoundary == null) throw GmailException.Bad("batch answer without a boundary");
        var parts = ParseBatch(Encoding.UTF8.GetString(data), responseBoundary);
        return calls.Select((_, i) => parts.TryGetValue("item" + i, out var a) ? a : null).ToList();
    }

    internal static byte[] BatchBody(IReadOnlyList<BatchCall> calls, string boundary)
    {
        using var ms = new MemoryStream();
        void Line(string s = "") { var b = Encoding.UTF8.GetBytes(s + "\r\n"); ms.Write(b); }
        for (int i = 0; i < calls.Count; i++)
        {
            var c = calls[i];
            Line("--" + boundary);
            Line("Content-Type: application/http");
            Line($"Content-ID: <item{i}>");
            Line();
            Line($"{c.Method} {c.Path} HTTP/1.1");
            if (c.Body != null)
            {
                Line("Content-Type: application/json");
                Line("Content-Length: " + c.Body.Length);
                Line();
                ms.Write(c.Body);
                Line();
            }
            else Line();
        }
        Line($"--{boundary}--");
        return ms.ToArray();
    }

    internal static string? Boundary(string contentType)
    {
        foreach (var piece in contentType.Split(';'))
        {
            var kv = piece.Trim();
            if (kv.StartsWith("boundary=", StringComparison.OrdinalIgnoreCase)) return kv["boundary=".Length..].Trim('"');
        }
        return null;
    }

    /// <summary>Answers keyed by Content-ID without the "response-" prefix (item3).</summary>
    internal static Dictionary<string, BatchAnswer> ParseBatch(string text, string boundary)
    {
        text = text.Replace("\r\n", "\n");
        var result = new Dictionary<string, BatchAnswer>();
        foreach (var part in text.Split("--" + boundary))
        {
            // Part headers, blank line, HTTP status line and headers, blank line, body.
            var sections = part.Split("\n\n");
            if (sections.Length < 2) continue;
            var idLine = sections[0].Split('\n').FirstOrDefault(l => l.StartsWith("content-id:", StringComparison.OrdinalIgnoreCase));
            if (idLine == null) continue;
            var id = idLine["content-id:".Length..].Trim().Trim('<', '>');
            if (id.StartsWith("response-", StringComparison.Ordinal)) id = id["response-".Length..];
            var statusLine = sections[1].Split('\n').FirstOrDefault();
            if (statusLine == null || !statusLine.StartsWith("HTTP/", StringComparison.Ordinal)) continue;
            var pieces = statusLine.Split(' ');
            if (pieces.Length < 2 || !int.TryParse(pieces[1], out var status)) continue;
            var body = string.Join("\n\n", sections.Skip(2)).Trim();
            result[id] = new BatchAnswer(status, body);
        }
        return result;
    }

    internal static EmailMessage? ParseMessage(JsonNode json)
    {
        var id = Str(json["id"]);
        if (id == null) return null;
        var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var h in json["payload"]?["headers"] as JsonArray ?? [])
        {
            var name = Str(h?["name"]);
            var value = Str(h?["value"]);
            if (name != null && value != null) headers[name] = value;
        }
        var from = EmailAddressParser.Parse(headers.GetValueOrDefault("From") ?? "");
        var millis = long.TryParse(Str(json["internalDate"]), out var ms) ? ms : 0;
        var size = long.TryParse(Str(json["sizeEstimate"]), out var sz) ? sz : 0;
        var post = headers.GetValueOrDefault("List-Unsubscribe-Post")?.ToLowerInvariant().Replace(" ", "");
        return new EmailMessage
        {
            Id = id,
            ThreadId = Str(json["threadId"]) ?? "",
            SenderName = from.Name,
            SenderEmail = from.Email,
            Subject = headers.GetValueOrDefault("Subject") ?? "",
            Date = DateTimeOffset.FromUnixTimeMilliseconds(millis),
            SizeBytes = size,
            LabelIds = (json["labelIds"] as JsonArray ?? []).Select(Str).Where(s => s != null).Select(s => s!).ToHashSet(),
            ListUnsubscribe = headers.GetValueOrDefault("List-Unsubscribe"),
            OneClickPost = post?.Contains("list-unsubscribe=one-click") ?? false,
        };
    }

    internal static string? Str(JsonNode? n)
    {
        if (n is not JsonValue v) return null;
        if (v.TryGetValue<string>(out var s)) return s;
        if (v.TryGetValue<long>(out var l)) return l.ToString(System.Globalization.CultureInfo.InvariantCulture);
        if (v.TryGetValue<double>(out var d)) return d.ToString(System.Globalization.CultureInfo.InvariantCulture);
        return null;
    }

    static int? Int(JsonNode? n) => int.TryParse(Str(n), out var i) ? i : null;

    // ---------- HTTP ----------

    async Task<JsonNode> GetJsonAsync(string path, List<(string, string)>? query, CancellationToken ct)
    {
        var url = ApiBase + path;
        if (query is { Count: > 0 })
            url += "?" + string.Join('&', query.Select(q => Uri.EscapeDataString(q.Item1) + "=" + Uri.EscapeDataString(q.Item2)));
        var (data, _) = await CallAsync(HttpMethod.Get, url, null, null, ct);
        try { return JsonNode.Parse(data) ?? throw GmailException.Bad("not JSON"); }
        catch (JsonException) { throw GmailException.Bad("not JSON"); }
    }

    /// <summary>Authorized request with one token refresh on 401 and backoff on 429 and 5xx.</summary>
    internal async Task<(byte[] Data, string? ContentType)> CallAsync(HttpMethod method, string url, byte[]? body, string? contentType, CancellationToken ct)
    {
        bool force = false;
        int attempt = 0;
        while (true)
        {
            ct.ThrowIfCancellationRequested();
            var token = await _tokens.GetAccessTokenAsync(force, ct);
            using var req = new HttpRequestMessage(method, url);
            req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
            if (body != null)
            {
                req.Content = new ByteArrayContent(body);
                req.Content.Headers.TryAddWithoutValidation("Content-Type", contentType ?? "application/json");
            }
            using var resp = await _http.SendAsync(req, ct);
            var data = await resp.Content.ReadAsByteArrayAsync(ct);
            var status = (int)resp.StatusCode;
            if (status is >= 200 and < 300) return (data, resp.Content.Headers.ContentType?.ToString());
            if (status == 401)
            {
                if (force) throw new GmailException(GmailErrorKind.Unauthorized, L.T("Google refused the sign-in. Connect Gmail again."), 401);
                force = true;
                continue;
            }
            var text = Encoding.UTF8.GetString(data);
            var answer = new BatchAnswer(status, text);
            if (status == 429 || status >= 500 || (status == 403 && answer.IsRateLimit))
            {
                attempt++;
                if (attempt > 5)
                    throw status is 429 or 403
                        ? new GmailException(GmailErrorKind.RateLimited, L.T("Gmail asked to slow down. Try again in a minute."), status)
                        : GmailException.Http(status, Message(text));
                await _delay(TimeSpan.FromMilliseconds(500 * Math.Pow(2, attempt)), ct);
                continue;
            }
            throw GmailException.Http(status, Message(text));
        }
    }

    internal static string Message(string body)
    {
        try
        {
            var msg = JsonNode.Parse(body)?["error"]?["message"];
            if (Str(msg) is { } s) return s;
        }
        catch { }
        return body.Length > 200 ? body[..200] : body;
    }
}
