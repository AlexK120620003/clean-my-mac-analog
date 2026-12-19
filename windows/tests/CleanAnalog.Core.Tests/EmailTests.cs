using System.Net;
using System.Net.Http;
using System.Text;
using System.Text.Json.Nodes;
using CleanAnalog.Core.Email;

namespace CleanAnalog.Core.Tests;

/// <summary>Answers HTTP calls from a function; records every request. Nothing leaves the PC.</summary>
sealed class FakeHandler(Func<HttpRequestMessage, string, HttpResponseMessage> answer) : HttpMessageHandler
{
    public List<(HttpRequestMessage Request, string Body)> Calls { get; } = [];

    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
    {
        var body = request.Content == null ? "" : await request.Content.ReadAsStringAsync(ct);
        lock (Calls) Calls.Add((request, body));
        return answer(request, body);
    }

    public static HttpResponseMessage Json(string json, HttpStatusCode code = HttpStatusCode.OK) =>
        new(code) { Content = new StringContent(json, Encoding.UTF8, "application/json") };
}

sealed class FixedTokens : IAccessTokenProvider
{
    public int Refreshes;
    public Task<string> GetAccessTokenAsync(bool forceRefresh, CancellationToken ct)
    {
        if (forceRefresh) Refreshes++;
        return Task.FromResult(forceRefresh ? "fresh-token" : "old-token");
    }
}

public class PkceTests
{
    [Fact]
    public void ChallengeIsBase64UrlSha256WithoutPadding()
    {
        // SHA-256("abc") = ba7816bf…15ad (FIPS 180-2 test vector), base64url without "=".
        Assert.Equal("ungWv48Bz-pBQUDeXa4iI7ADYaOWF3qctBD_YfIAFa0", Pkce.Challenge("abc"));
    }

    [Fact]
    public void VerifierIsUrlSafeAndLongEnough()
    {
        var v = Pkce.CreateVerifier();
        Assert.InRange(v.Length, 43, 128);
        Assert.Matches("^[A-Za-z0-9_-]+$", v);
        Assert.NotEqual(v, Pkce.CreateVerifier());
    }

    [Fact]
    public void AuthorizationUrlCarriesEveryParameter()
    {
        var client = GoogleOAuthClient.Create(" 123-abc.apps.googleusercontent.com ", "s3cret");
        var url = new Uri(GoogleAuth.BuildAuthorizationUrl(client, "http://127.0.0.1:50123", "CHALLENGE", "st/ate"));
        Assert.Equal("accounts.google.com", url.Host);
        var q = LoopbackListener.ParseRequestLine("GET " + url.PathAndQuery + " HTTP/1.1");
        Assert.Equal("123-abc.apps.googleusercontent.com", q["client_id"]);
        Assert.Equal("http://127.0.0.1:50123", q["redirect_uri"]);
        Assert.Equal("code", q["response_type"]);
        Assert.Equal("https://www.googleapis.com/auth/gmail.modify", q["scope"]);
        Assert.Equal("CHALLENGE", q["code_challenge"]);
        Assert.Equal("S256", q["code_challenge_method"]);
        Assert.Equal("st/ate", q["state"]);
        Assert.Equal("offline", q["access_type"]);
        Assert.DoesNotContain("s3cret", url.ToString());
    }

    [Fact]
    public void ClientValidation()
    {
        Assert.True(GoogleOAuthClient.Create("1-a.apps.googleusercontent.com", "x").LooksValid);
        Assert.False(GoogleOAuthClient.Create("1-a.example.com", "x").LooksValid);
        Assert.False(GoogleOAuthClient.Create("1-a.apps.googleusercontent.com", " ").LooksValid);
    }

    [Fact]
    public void ParsesTokenAnswers()
    {
        var t = GoogleAuth.ParseTokenResponse("""{"access_token":"ya29.x","expires_in":3599,"refresh_token":"1//r","scope":"https://www.googleapis.com/auth/gmail.modify","token_type":"Bearer"}""");
        Assert.Equal("ya29.x", t.AccessToken);
        Assert.Equal(3599, t.ExpiresIn);
        Assert.Equal("1//r", t.RefreshToken);
        Assert.Null(t.Error);
        Assert.Equal("invalid_grant", GoogleAuth.ParseTokenResponse("""{"error":"invalid_grant","error_description":"Token has been expired or revoked."}""").Error);
        Assert.Equal("bad_response", GoogleAuth.ParseTokenResponse("<html>").Error);
    }

    [Fact]
    public void ParsesRedirectRequestLine()
    {
        var q = LoopbackListener.ParseRequestLine("GET /?state=a%2Fb&code=4%2F0Ab&scope=x+y HTTP/1.1");
        Assert.Equal("a/b", q["state"]);
        Assert.Equal("4/0Ab", q["code"]);
        Assert.Equal("x y", q["scope"]);
        Assert.Empty(LoopbackListener.ParseRequestLine("POST /?code=1 HTTP/1.1"));
    }
}

public class GoogleAuthTests
{
    static GoogleAuth Auth(FakeHandler handler, MemorySecretStore store, BrowserLauncher? browser = null) =>
        new(new HttpClient(handler), store, browser ?? (_ => { }));

    [Fact]
    public async Task RefreshesAndCachesAccessToken()
    {
        var handler = new FakeHandler((_, _) => FakeHandler.Json("""{"access_token":"A1","expires_in":3600}"""));
        var store = new MemorySecretStore();
        store.Save(new GoogleSecrets { ClientId = "c.apps.googleusercontent.com", ClientSecret = "s", RefreshToken = "R" });
        var auth = Auth(handler, store);
        Assert.Equal("A1", await auth.GetAccessTokenAsync(false, default));
        Assert.Equal("A1", await auth.GetAccessTokenAsync(false, default));
        Assert.Single(handler.Calls);
        var (req, body) = handler.Calls[0];
        Assert.Equal(GoogleAuth.TokenUrl, req.RequestUri!.ToString());
        Assert.Contains("grant_type=refresh_token", body);
        Assert.Contains("refresh_token=R", body);
        await auth.GetAccessTokenAsync(true, default);
        Assert.Equal(2, handler.Calls.Count);
    }

    [Fact]
    public async Task InvalidGrantClearsRefreshToken()
    {
        var handler = new FakeHandler((_, _) => FakeHandler.Json("""{"error":"invalid_grant"}""", HttpStatusCode.BadRequest));
        var store = new MemorySecretStore();
        store.Save(new GoogleSecrets { ClientId = "c.apps.googleusercontent.com", ClientSecret = "s", RefreshToken = "R", Account = "a@b.c" });
        var auth = Auth(handler, store);
        var ex = await Assert.ThrowsAsync<GoogleAuthException>(() => auth.GetAccessTokenAsync(false, default));
        Assert.Equal(GoogleAuthErrorKind.SignInExpired, ex.Kind);
        Assert.Null(store.Load().RefreshToken);
        Assert.Equal("c.apps.googleusercontent.com", store.Load().ClientId);
    }

    [Fact]
    public async Task NoClientOrTokenIsReported()
    {
        var auth = Auth(new FakeHandler((_, _) => throw new InvalidOperationException("no call expected")), new MemorySecretStore());
        Assert.Equal(GoogleAuthErrorKind.NoClient, (await Assert.ThrowsAsync<GoogleAuthException>(() => auth.GetAccessTokenAsync(false, default))).Kind);
        auth.SaveClient(GoogleOAuthClient.Create("c.apps.googleusercontent.com", "s"));
        Assert.Equal(GoogleAuthErrorKind.NotSignedIn, (await Assert.ThrowsAsync<GoogleAuthException>(() => auth.GetAccessTokenAsync(false, default))).Kind);
    }

    [Fact]
    public async Task LoopbackSignInExchangesCodeWithVerifier()
    {
        // The "browser" is this test: it calls the loopback redirect on 127.0.0.1 itself.
        var handler = new FakeHandler((_, _) => FakeHandler.Json("""{"access_token":"A","refresh_token":"R2","expires_in":3600,"scope":"https://www.googleapis.com/auth/gmail.modify"}"""));
        var store = new MemorySecretStore();
        store.Save(new GoogleSecrets { ClientId = "c.apps.googleusercontent.com", ClientSecret = "s" });
        string? challenge = null;
        Task? browserCall = null;
        var auth = Auth(handler, store, url =>
        {
            var q = LoopbackListener.ParseRequestLine("GET " + url.PathAndQuery + " HTTP/1.1");
            challenge = q["code_challenge"];
            Assert.StartsWith("http://127.0.0.1:", q["redirect_uri"]);
            browserCall = Task.Run(async () =>
            {
                using var local = new HttpClient();
                await local.GetStringAsync($"{q["redirect_uri"]}/?state={Uri.EscapeDataString(q["state"])}&code=AUTH-CODE&scope={Uri.EscapeDataString(GoogleAuth.Scope)}");
            });
        });
        await auth.SignInAsync(default);
        await browserCall!;
        Assert.Equal("R2", store.Load().RefreshToken);
        var body = handler.Calls.Single().Body;
        Assert.Contains("code=AUTH-CODE", body);
        Assert.Contains("grant_type=authorization_code", body);
        var verifier = Uri.UnescapeDataString(body.Split('&').First(p => p.StartsWith("code_verifier=")).Split('=')[1]);
        Assert.Equal(challenge, Pkce.Challenge(verifier));
        Assert.Equal("A", await auth.GetAccessTokenAsync(false, default));
    }

    [Fact]
    public async Task SignInRejectsWrongState()
    {
        var store = new MemorySecretStore();
        store.Save(new GoogleSecrets { ClientId = "c.apps.googleusercontent.com", ClientSecret = "s" });
        Task? browserCall = null;
        var auth = Auth(new FakeHandler((_, _) => throw new InvalidOperationException("no token call expected")), store, url =>
        {
            var q = LoopbackListener.ParseRequestLine("GET " + url.PathAndQuery + " HTTP/1.1");
            browserCall = Task.Run(async () => { using var local = new HttpClient(); await local.GetStringAsync($"{q["redirect_uri"]}/?state=forged&code=X"); });
        });
        var ex = await Assert.ThrowsAsync<GoogleAuthException>(() => auth.SignInAsync(default));
        Assert.Equal(GoogleAuthErrorKind.Failed, ex.Kind);
        await browserCall!;
        Assert.Null(store.Load().RefreshToken);
    }

    [Fact]
    public void ProtectedStoreRoundTripsThroughProtector()
    {
        var dir = Path.Combine(Path.GetTempPath(), "ca-test-" + Guid.NewGuid().ToString("N")[..8]);
        try
        {
            var file = Path.Combine(dir, "secrets.bin");
            var store = new ProtectedSecretStore(file, new XorProtector());
            Assert.Null(store.Load().RefreshToken);
            store.Save(new GoogleSecrets { ClientId = "id", ClientSecret = "sec", RefreshToken = "refresh-123" });
            Assert.DoesNotContain("refresh-123", File.ReadAllText(file));
            Assert.Equal("refresh-123", new ProtectedSecretStore(file, new XorProtector()).Load().RefreshToken);
        }
        finally { try { Directory.Delete(dir, true); } catch { } }
    }

    [Fact]
    public void DpapiProtectorRoundTrips()
    {
        var p = new CleanAnalog.Platform.Email.DpapiProtector();
        var data = Encoding.UTF8.GetBytes("refresh-token-value");
        var sealedBytes = p.Protect(data);
        Assert.NotEqual(data, sealedBytes);
        Assert.Equal(data, p.Unprotect(sealedBytes));
    }

    sealed class XorProtector : ISecretProtector
    {
        public byte[] Protect(byte[] data) => data.Select(b => (byte)(b ^ 0x5A)).ToArray();
        public byte[] Unprotect(byte[] data) => Protect(data);
    }
}

public class GmailClientTests
{
    [Fact]
    public async Task RetriesOnceWithFreshTokenAfter401()
    {
        var handler = new FakeHandler((req, _) => req.Headers.Authorization?.Parameter == "fresh-token"
            ? FakeHandler.Json("""{"emailAddress":"Me@Example.com","messagesTotal":42,"historyId":"777"}""")
            : FakeHandler.Json("""{"error":{"message":"Invalid Credentials"}}""", HttpStatusCode.Unauthorized));
        var tokens = new FixedTokens();
        var client = new GmailClient(new HttpClient(handler), tokens, (_, _) => Task.CompletedTask);
        var p = await client.ProfileAsync(default);
        Assert.Equal("me@example.com", p.Email);
        Assert.Equal(42, p.MessagesTotal);
        Assert.Equal("777", p.HistoryId);
        Assert.Equal(1, tokens.Refreshes);
        Assert.Equal(2, handler.Calls.Count);
    }

    [Fact]
    public async Task ModifySendsBatchModify()
    {
        var handler = new FakeHandler((_, _) => new HttpResponseMessage(HttpStatusCode.NoContent));
        var client = new GmailClient(new HttpClient(handler), new FixedTokens(), (_, _) => Task.CompletedTask);
        await client.ModifyAsync(["a", "b"], null, [GmailLabel.Inbox], default);
        var (req, body) = handler.Calls.Single();
        Assert.EndsWith("messages/batchModify", req.RequestUri!.AbsolutePath);
        var json = JsonNode.Parse(body)!;
        Assert.Equal(2, json["ids"]!.AsArray().Count);
        Assert.Equal("INBOX", json["removeLabelIds"]![0]!.GetValue<string>());
    }

    [Fact]
    public void ParsesMetadataMessage()
    {
        var json = JsonNode.Parse("""
        {"id":"m1","threadId":"t1","labelIds":["INBOX","UNREAD","CATEGORY_PROMOTIONS"],"sizeEstimate":12345,"internalDate":"1700000000000",
         "payload":{"headers":[{"name":"From","value":"\"Daily Deals\" <Deals@News.Shop.com>"},{"name":"Subject","value":"50% off"},
           {"name":"List-Unsubscribe","value":"<mailto:u@shop.com>, <https://shop.com/u?id=1>"},{"name":"List-Unsubscribe-Post","value":"List-Unsubscribe=One-Click"}]}}
        """)!;
        var m = GmailClient.ParseMessage(json)!;
        Assert.Equal("Daily Deals", m.SenderName);
        Assert.Equal("deals@news.shop.com", m.SenderEmail);
        Assert.Equal(12345, m.SizeBytes);
        Assert.True(m.IsUnread && m.IsInInbox);
        Assert.Equal(DateTimeOffset.FromUnixTimeMilliseconds(1700000000000), m.Date);
        Assert.True(m.OneClickPost);
        Assert.NotNull(m.Unsubscribe);
    }

    [Fact]
    public void ParsesBatchAnswer()
    {
        var text = "--batch_X\r\nContent-Type: application/http\r\nContent-ID: <response-item0>\r\n\r\nHTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\r\n{\"id\":\"m1\"}\r\n"
                 + "--batch_X\r\nContent-Type: application/http\r\nContent-ID: <response-item1>\r\n\r\nHTTP/1.1 429 Too Many Requests\r\n\r\n{\"error\":{}}\r\n--batch_X--";
        var parts = GmailClient.ParseBatch(text, "batch_X");
        Assert.Equal(200, parts["item0"].Status);
        Assert.Contains("m1", parts["item0"].Body);
        Assert.Equal(429, parts["item1"].Status);
        Assert.Equal("batch_X", GmailClient.Boundary("multipart/mixed; boundary=batch_X"));
    }

    [Fact]
    public void ParsesHistoryChanges()
    {
        var json = JsonNode.Parse("""
        {"historyId":"900","history":[
          {"messagesAdded":[{"message":{"id":"n1","labelIds":["INBOX"]}}]},
          {"labelsRemoved":[{"message":{"id":"o1","labelIds":["CATEGORY_SOCIAL"]}}]},
          {"messagesDeleted":[{"message":{"id":"n1"}}]}]}
        """)!;
        var page = GmailClient.ParseHistory(json);
        Assert.Equal("900", page.HistoryId);
        Assert.DoesNotContain("n1", page.Added.Keys);
        Assert.Contains("n1", page.Deleted);
        Assert.Contains("CATEGORY_SOCIAL", page.Labels["o1"]);
    }
}

public class EmailParsingTests
{
    [Theory]
    [InlineData("\"Doe, Jane\" <Jane@Example.com>", "Doe, Jane", "jane@example.com")]
    [InlineData("<noreply@x.io>", "noreply@x.io", "noreply@x.io")]
    [InlineData("bob@example.com (Bob)", "Bob", "bob@example.com")]
    public void ParsesFromHeader(string value, string name, string email)
    {
        var (n, e) = EmailAddressParser.Parse(value);
        Assert.Equal(name, n);
        Assert.Equal(email, e);
    }

    [Fact]
    public void UnsubscribeHeader()
    {
        var o = UnsubscribeOptions.Parse("<mailto:leave@list.org?subject=unsub>, <https://list.org/u/1>", oneClickPost: true);
        Assert.Single(o.MailtoUrls);
        Assert.Single(o.WebUrls);
        // One-click POSTs to the first web link, which must be HTTPS (RFC 8058).
        Assert.Equal(UnsubscribeMethod.OneClick, o.Method);
        Assert.Equal(new Uri("https://list.org/u/1"), o.OneClickUrl);
        var web = UnsubscribeOptions.Parse("<https://a.com/u>", oneClickPost: true);
        Assert.Equal(new Uri("https://a.com/u"), web.OneClickUrl);
        var plainHttp = UnsubscribeOptions.Parse("<http://a.com/u>", oneClickPost: true);
        Assert.Null(plainHttp.OneClickUrl);
        Assert.Equal(UnsubscribeMethod.Web, plainHttp.Method);
        Assert.True(UnsubscribeOptions.Parse("garbage", false).IsEmpty);
    }
}

public class EmailAnalysisTests
{
    static readonly DateTimeOffset Now = new(2026, 6, 1, 12, 0, 0, TimeSpan.Zero);
    static int _n;

    static EmailMessage Msg(string from, params string[] labels) => new()
    {
        Id = "m" + Interlocked.Increment(ref _n), ThreadId = "t", SenderName = from, SenderEmail = from, Subject = "s",
        Date = Now.AddDays(-1), SizeBytes = 1000, LabelIds = [.. labels],
    };

    [Fact]
    public void InboxOnlyKeepsMailStillInTheInbox()
    {
        var inbox = Msg("n@list.com", "INBOX", "CATEGORY_PROMOTIONS");
        var archived = Msg("n@list.com", "CATEGORY_PROMOTIONS");
        var trashed = Msg("n@list.com", "TRASH");
        var all = new[] { inbox, archived, trashed }.ToDictionary(m => m.Id);
        var ids = EmailAnalysis.InboxOnly([inbox.Id, archived.Id, trashed.Id, inbox.Id, "missing"], id => all.GetValueOrDefault(id));
        Assert.Equal([inbox.Id], ids);
    }

    [Fact]
    public void ClassifiesByCategory()
    {
        var promoOld = Msg("p@x.com", "CATEGORY_PROMOTIONS");
        var old = new EmailMessage { Id = "old", ThreadId = "t", SenderName = "p", SenderEmail = "p@x.com", Subject = "", Date = Now.AddDays(-400), SizeBytes = 10, LabelIds = ["CATEGORY_PROMOTIONS"] };
        var big = new EmailMessage { Id = "big", ThreadId = "t", SenderName = "b", SenderEmail = "big@x.com", Subject = "", Date = Now, SizeBytes = 6L * 1024 * 1024, LabelIds = ["INBOX"] };
        var bigStarred = new EmailMessage { Id = "bs", ThreadId = "t", SenderName = "b", SenderEmail = "big@x.com", Subject = "", Date = Now, SizeBytes = 6L * 1024 * 1024, LabelIds = ["INBOX", "STARRED"] };
        var spam = Msg("s@spam.com", "SPAM", "CATEGORY_PROMOTIONS");
        var trashed = Msg("p@x.com", "TRASH", "CATEGORY_PROMOTIONS");
        var draft = Msg("me@x.com", "DRAFT");
        var sub = new EmailMessage { Id = "sub", ThreadId = "t", SenderName = "N", SenderEmail = "n@list.com", Subject = "", Date = Now, SizeBytes = 5, LabelIds = ["INBOX"], ListUnsubscribe = "<https://list.com/u>" };

        Assert.True(EmailCategory.OldPromotions.Includes(old, Now));
        Assert.False(EmailCategory.OldPromotions.Includes(promoOld, Now));
        Assert.True(EmailCategory.Promotions.Includes(promoOld, Now));
        Assert.True(EmailCategory.LargeEmails.Includes(big, Now));
        Assert.False(EmailCategory.LargeEmails.Includes(bigStarred, Now));
        Assert.True(EmailCategory.Spam.Includes(spam, Now));
        Assert.False(EmailCategory.Promotions.Includes(spam, Now));
        Assert.False(EmailCategory.Promotions.Includes(trashed, Now));
        Assert.True(EmailCategory.Drafts.Includes(draft, Now));
        Assert.False(EmailCategory.TopSenders.Includes(draft, Now));
        Assert.True(EmailCategory.Subscriptions.Includes(sub, Now));
        Assert.False(EmailCategory.Subscriptions.Includes(big, Now));
    }

    [Fact]
    public void GroupsBySenderAndNeverOpenedNeedsThreeUnread()
    {
        var list = new List<EmailMessage>
        {
            Msg("a@x.com", "UNREAD"), Msg("a@x.com", "UNREAD"), Msg("a@x.com", "UNREAD"),
            Msg("b@x.com", "UNREAD"), Msg("b@x.com", "UNREAD"), Msg("b@x.com"),
            Msg("c@x.com", "UNREAD"), Msg("c@x.com", "UNREAD"),
        };
        var top = EmailAnalysis.Rows(EmailCategory.TopSenders, list, Now);
        Assert.Equal(3, top.Count);
        Assert.Equal(3, top[0].Count);
        var never = EmailAnalysis.Rows(EmailCategory.NeverOpened, list, Now);
        Assert.Equal("a@x.com", Assert.Single(never).SenderEmail);
        var sum = EmailAnalysis.Summarize(list, Now);
        Assert.Equal(8, sum.Messages);
        Assert.Equal(7.0 / 8, sum.UnreadShare, 3);
    }

    [Fact]
    public async Task DemoMailboxIsDeterministicAndActionsStayInMemory()
    {
        var demo = new DemoEmailService(Now, TimeSpan.Zero);
        var snap = await demo.ScanAsync(null, 25_000, null, default);
        var again = await new DemoEmailService(Now, TimeSpan.Zero).ScanAsync(null, 25_000, null, default);
        Assert.Equal(snap.Messages.Count, again.Messages.Count);
        Assert.Equal(DemoEmailService.Account, snap.Account);
        Assert.NotEmpty(EmailAnalysis.Rows(EmailCategory.Subscriptions, snap.Messages.Values, Now));
        Assert.NotEmpty(EmailAnalysis.Rows(EmailCategory.Drafts, snap.Messages.Values, Now));

        var inbox = snap.Messages.Values.Where(m => m.IsInInbox).Take(3).Select(m => m.Id).ToList();
        await demo.TrashAsync(inbox, default);
        var after = await demo.ScanAsync(snap, 25_000, null, default);
        Assert.All(inbox, id => Assert.True(after.Messages[id].IsTrashed));
        await demo.UntrashAsync(inbox, default);
        after = await demo.ScanAsync(after, 25_000, null, default);
        Assert.All(inbox, id => Assert.False(after.Messages[id].IsTrashed));
    }

    [Fact]
    public void SnapshotStoreRoundTrips()
    {
        var dir = Path.Combine(Path.GetTempPath(), "ca-test-" + Guid.NewGuid().ToString("N")[..8]);
        try
        {
            var store = new EmailSnapshotStore(dir);
            var snap = new EmailSnapshot { Account = "me@x.com", HistoryId = "5", UpdatedAt = Now };
            var m = Msg("a@x.com", "INBOX");
            snap.Messages[m.Id] = m;
            snap.Unsubscribed["a@x.com"] = Now;
            store.Save(snap);
            var back = store.Load("me@x.com")!;
            Assert.Equal("5", back.HistoryId);
            Assert.True(back.Messages[m.Id].IsInInbox);
            Assert.Contains("a@x.com", back.Unsubscribed.Keys);
            store.Delete("me@x.com");
            Assert.Null(store.Load("me@x.com"));
        }
        finally { try { Directory.Delete(dir, true); } catch { } }
    }
}
