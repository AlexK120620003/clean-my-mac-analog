using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using CleanAnalog.Core.Localization;

namespace CleanAnalog.Core.Email;

/// <summary>The OAuth client the user created in their own Google Cloud project (type "Desktop app").</summary>
public sealed record GoogleOAuthClient(string ClientId, string ClientSecret)
{
    public static GoogleOAuthClient Create(string id, string secret) => new(id.Trim(), secret.Trim());
    public bool LooksValid => ClientId.EndsWith(".apps.googleusercontent.com", StringComparison.Ordinal) && ClientSecret.Length > 0;
}

/// <summary>What is kept on this PC for Gmail: the client and the refresh token. Stored encrypted (DPAPI).</summary>
public sealed record GoogleSecrets
{
    public string? ClientId { get; init; }
    public string? ClientSecret { get; init; }
    public string? RefreshToken { get; init; }
    /// <summary>The connected address, for the header and the snapshot file.</summary>
    public string? Account { get; init; }

    public GoogleOAuthClient? Client => ClientId is { Length: > 0 } && ClientSecret is { Length: > 0 } ? new(ClientId, ClientSecret) : null;
}

/// <summary>Encrypts bytes for the current Windows user (DPAPI in Platform, a fake in tests).</summary>
public interface ISecretProtector
{
    byte[] Protect(byte[] plain);
    byte[] Unprotect(byte[] protectedData);
}

public interface ISecretStore
{
    GoogleSecrets Load();
    void Save(GoogleSecrets secrets);
}

/// <summary>One encrypted file. Unreadable or tampered files read as empty.</summary>
public sealed class ProtectedSecretStore(string filePath, ISecretProtector protector) : ISecretStore
{
    public string FilePath { get; } = filePath;

    public GoogleSecrets Load()
    {
        try
        {
            if (!File.Exists(FilePath)) return new();
            var plain = protector.Unprotect(File.ReadAllBytes(FilePath));
            return JsonSerializer.Deserialize<GoogleSecrets>(plain) ?? new();
        }
        catch { return new(); }
    }

    public void Save(GoogleSecrets secrets)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(FilePath)!);
        var data = protector.Protect(JsonSerializer.SerializeToUtf8Bytes(secrets));
        var tmp = FilePath + ".tmp";
        File.WriteAllBytes(tmp, data);
        File.Move(tmp, FilePath, overwrite: true);
    }
}

public sealed class MemorySecretStore : ISecretStore
{
    GoogleSecrets _s = new();
    public GoogleSecrets Load() => _s;
    public void Save(GoogleSecrets secrets) => _s = secrets;
}

public enum GoogleAuthErrorKind { NoClient, NotSignedIn, SignInExpired, Cancelled, Denied, TimedOut, Failed }

public sealed class GoogleAuthException(GoogleAuthErrorKind kind, string message, string? code = null) : Exception(message)
{
    public GoogleAuthErrorKind Kind { get; } = kind;
    /// <summary>OAuth error code ("invalid_grant", "access_denied").</summary>
    public string? Code { get; } = code;

    public static GoogleAuthException Denied(string code) => new(GoogleAuthErrorKind.Denied,
        code == "access_denied" ? L.T("Access was not granted in the browser.") : L.F("Google refused the sign-in: {0}.", code), code);
}

/// <summary>PKCE helpers (RFC 7636, S256).</summary>
public static class Pkce
{
    public static string RandomUrlSafe(int bytes) => Base64Url(RandomNumberGenerator.GetBytes(bytes));
    public static string CreateVerifier() => RandomUrlSafe(64);
    public static string Challenge(string verifier) => Base64Url(SHA256.HashData(Encoding.ASCII.GetBytes(verifier)));
    public static string Base64Url(byte[] data) => Convert.ToBase64String(data).Replace('+', '-').Replace('/', '_').TrimEnd('=');
}

public sealed record TokenResponse(string? AccessToken, int ExpiresIn, string? RefreshToken, string? Scope, string? Error);

/// <summary>Opens the system browser. The App passes Process.Start; tests pass a fake.</summary>
public delegate void BrowserLauncher(Uri url);

/// <summary>
/// Google sign-in for a desktop app: PKCE, the system browser, and a one-shot HTTP listener on
/// 127.0.0.1 (a random port) for the redirect, Google's loopback flow. The refresh token is kept
/// in <see cref="ISecretStore"/> (DPAPI-encrypted on Windows).
/// </summary>
public sealed class GoogleAuth : IAccessTokenProvider
{
    public const string Scope = "https://www.googleapis.com/auth/gmail.modify";
    public const string AuthUrl = "https://accounts.google.com/o/oauth2/v2/auth";
    public const string TokenUrl = "https://oauth2.googleapis.com/token";
    public const string RevokeUrl = "https://oauth2.googleapis.com/revoke";

    readonly HttpClient _http;
    readonly ISecretStore _store;
    readonly BrowserLauncher _open;
    readonly SemaphoreSlim _gate = new(1, 1);
    string? _accessToken;
    DateTimeOffset _expiresAt = DateTimeOffset.MinValue;

    public GoogleAuth(HttpClient http, ISecretStore store, BrowserLauncher openBrowser)
    {
        _http = http; _store = store; _open = openBrowser;
    }

    public TimeSpan SignInTimeout { get; init; } = TimeSpan.FromMinutes(5);

    public GoogleSecrets Secrets => _store.Load();
    public bool HasRefreshToken => _store.Load().RefreshToken is { Length: > 0 };

    public void SaveClient(GoogleOAuthClient client) => _store.Save(_store.Load() with { ClientId = client.ClientId, ClientSecret = client.ClientSecret });

    /// <summary>Forgets the client, the token and the account.</summary>
    public void ForgetAll() { _store.Save(new GoogleSecrets()); _accessToken = null; _expiresAt = DateTimeOffset.MinValue; }

    public void SetAccount(string account) => _store.Save(_store.Load() with { Account = account });

    public static string BuildAuthorizationUrl(GoogleOAuthClient client, string redirectUri, string codeChallenge, string state)
    {
        var q = new (string, string)[]
        {
            ("client_id", client.ClientId),
            ("redirect_uri", redirectUri),
            ("response_type", "code"),
            ("scope", Scope),
            ("code_challenge", codeChallenge),
            ("code_challenge_method", "S256"),
            ("state", state),
            ("access_type", "offline"),
            // Without consent Google skips the refresh token on a second sign-in.
            ("prompt", "consent"),
        };
        return AuthUrl + "?" + string.Join('&', q.Select(p => p.Item1 + "=" + Uri.EscapeDataString(p.Item2)));
    }

    public static TokenResponse ParseTokenResponse(string json)
    {
        try
        {
            var n = JsonNode.Parse(json);
            if (n == null) return new(null, 0, null, null, "bad_response");
            int expires = int.TryParse(GmailClient.Str(n["expires_in"]), out var e) ? e : 3600;
            return new(GmailClient.Str(n["access_token"]), expires, GmailClient.Str(n["refresh_token"]), GmailClient.Str(n["scope"]), GmailClient.Str(n["error"]));
        }
        catch (JsonException) { return new(null, 0, null, null, "bad_response"); }
    }

    public static byte[] Form(IEnumerable<KeyValuePair<string, string>> fields) =>
        Encoding.ASCII.GetBytes(string.Join('&', fields.Select(f => Uri.EscapeDataString(f.Key) + "=" + Uri.EscapeDataString(f.Value))));

    /// <summary>Opens Google's consent page in the default browser and waits for the redirect.</summary>
    public async Task SignInAsync(CancellationToken ct)
    {
        var client = _store.Load().Client ?? throw new GoogleAuthException(GoogleAuthErrorKind.NoClient, L.T("Add your Google OAuth client first."));
        var verifier = Pkce.CreateVerifier();
        var state = Pkce.RandomUrlSafe(24);
        using var listener = LoopbackListener.Start();
        var redirect = $"http://127.0.0.1:{listener.Port}";
        _open(new Uri(BuildAuthorizationUrl(client, redirect, Pkce.Challenge(verifier), state)));

        var query = await listener.WaitForRedirectAsync(SignInTimeout, ct);
        if (query.TryGetValue("error", out var err)) throw GoogleAuthException.Denied(err);
        if (query.GetValueOrDefault("state") != state)
            throw new GoogleAuthException(GoogleAuthErrorKind.Failed, L.T("The browser answer did not match this sign-in. Try again."));
        if (!query.TryGetValue("code", out var code) || code.Length == 0)
            throw new GoogleAuthException(GoogleAuthErrorKind.Failed, L.T("Google sent no authorization code."));
        var granted = query.GetValueOrDefault("scope") ?? "";
        if (granted.Length > 0 && !granted.Contains("gmail.modify"))
            throw new GoogleAuthException(GoogleAuthErrorKind.Failed, L.T("Gmail access was not granted. Tick the Gmail box on Google's consent page."));

        var token = await TokenRequestAsync(new Dictionary<string, string>
        {
            ["code"] = code, ["code_verifier"] = verifier, ["redirect_uri"] = redirect, ["grant_type"] = "authorization_code",
            ["client_id"] = client.ClientId, ["client_secret"] = client.ClientSecret,
        }, ct);
        if (token.RefreshToken is not { Length: > 0 } refresh)
            throw new GoogleAuthException(GoogleAuthErrorKind.Failed, L.T("Google sent no refresh token."));
        _store.Save(_store.Load() with { RefreshToken = refresh });
        Store(token);
    }

    /// <summary>Revokes the token at Google (best effort) and forgets it here. The client stays.</summary>
    public async Task SignOutAsync()
    {
        var refresh = _store.Load().RefreshToken;
        if (refresh is { Length: > 0 })
        {
            try
            {
                using var content = new ByteArrayContent(Form([new("token", refresh)]));
                content.Headers.TryAddWithoutValidation("Content-Type", "application/x-www-form-urlencoded");
                using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(10));
                using var _ = await _http.PostAsync(RevokeUrl, content, cts.Token);
            }
            catch { }
        }
        _store.Save(_store.Load() with { RefreshToken = null, Account = null });
        _accessToken = null;
        _expiresAt = DateTimeOffset.MinValue;
    }

    public async Task<string> GetAccessTokenAsync(bool forceRefresh, CancellationToken ct)
    {
        await _gate.WaitAsync(ct);
        try
        {
            if (!forceRefresh && _accessToken != null && _expiresAt - DateTimeOffset.UtcNow > TimeSpan.FromSeconds(60)) return _accessToken;
            var s = _store.Load();
            var client = s.Client ?? throw new GoogleAuthException(GoogleAuthErrorKind.NoClient, L.T("Add your Google OAuth client first."));
            if (s.RefreshToken is not { Length: > 0 } refresh) throw new GoogleAuthException(GoogleAuthErrorKind.NotSignedIn, L.T("Connect Gmail first."));
            TokenResponse token;
            try
            {
                token = await TokenRequestAsync(new Dictionary<string, string>
                {
                    ["refresh_token"] = refresh, ["grant_type"] = "refresh_token",
                    ["client_id"] = client.ClientId, ["client_secret"] = client.ClientSecret,
                }, ct);
            }
            catch (GoogleAuthException e) when (e.Code == "invalid_grant")
            {
                _store.Save(_store.Load() with { RefreshToken = null });
                throw new GoogleAuthException(GoogleAuthErrorKind.SignInExpired,
                    L.T("Google ended the sign-in. While your Google Cloud project is in Testing, this happens every 7 days. Connect again."), e.Code);
            }
            Store(token);
            return _accessToken ?? throw new GoogleAuthException(GoogleAuthErrorKind.Failed, L.T("Google sent no access token."));
        }
        finally { _gate.Release(); }
    }

    void Store(TokenResponse t)
    {
        _accessToken = t.AccessToken;
        _expiresAt = DateTimeOffset.UtcNow.AddSeconds(t.ExpiresIn <= 0 ? 3600 : t.ExpiresIn);
    }

    async Task<TokenResponse> TokenRequestAsync(Dictionary<string, string> fields, CancellationToken ct)
    {
        using var content = new ByteArrayContent(Form(fields));
        content.Headers.TryAddWithoutValidation("Content-Type", "application/x-www-form-urlencoded");
        HttpResponseMessage resp;
        try { resp = await _http.PostAsync(TokenUrl, content, ct); }
        catch (HttpRequestException ex) { throw new GoogleAuthException(GoogleAuthErrorKind.Failed, L.F("Could not reach Google: {0}", ex.Message)); }
        using (resp)
        {
            var body = await resp.Content.ReadAsStringAsync(ct);
            var token = ParseTokenResponse(body);
            if (resp.StatusCode != HttpStatusCode.OK)
            {
                var code = token.Error ?? $"HTTP {(int)resp.StatusCode}";
                if (code == "invalid_client")
                    throw new GoogleAuthException(GoogleAuthErrorKind.Failed, L.T("Google does not know this client ID and secret. Check them in the setup steps."), code);
                throw GoogleAuthException.Denied(code);
            }
            return token;
        }
    }
}

/// <summary>Accepts one HTTP GET on 127.0.0.1 (random port), hands back its query, answers with a short page.</summary>
public sealed class LoopbackListener : IDisposable
{
    readonly TcpListener _listener;

    LoopbackListener(TcpListener l) { _listener = l; }

    public int Port => ((IPEndPoint)_listener.LocalEndpoint).Port;

    public static LoopbackListener Start()
    {
        var l = new TcpListener(IPAddress.Loopback, 0);
        l.Start();
        return new LoopbackListener(l);
    }

    public async Task<Dictionary<string, string>> WaitForRedirectAsync(TimeSpan timeout, CancellationToken ct)
    {
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(timeout);
        try
        {
            while (true)
            {
                using var client = await _listener.AcceptTcpClientAsync(cts.Token);
                var query = await HandleAsync(client, cts.Token);
                if (query != null) return query;
            }
        }
        catch (OperationCanceledException)
        {
            if (ct.IsCancellationRequested) throw new GoogleAuthException(GoogleAuthErrorKind.Cancelled, L.T("Sign-in was cancelled."));
            throw new GoogleAuthException(GoogleAuthErrorKind.TimedOut, L.T("No answer from the browser within 5 minutes."));
        }
    }

    static async Task<Dictionary<string, string>?> HandleAsync(TcpClient client, CancellationToken ct)
    {
        var stream = client.GetStream();
        var buffer = new byte[16384];
        int read = 0;
        // Read until the end of the request line.
        while (read < buffer.Length)
        {
            int n = await stream.ReadAsync(buffer.AsMemory(read), ct);
            if (n == 0) break;
            read += n;
            if (Array.IndexOf(buffer, (byte)'\n', 0, read) >= 0) break;
        }
        var request = Encoding.ASCII.GetString(buffer, 0, read);
        var query = ParseRequestLine(request.Split('\n')[0].TrimEnd('\r'));
        bool isAnswer = query.ContainsKey("code") || query.ContainsKey("error");
        var text = !isAnswer ? L.T("Waiting for Google…")
            : !query.ContainsKey("error") ? L.T("CleanAnalog is connected to Gmail. You can close this tab and go back to the app.")
            : L.T("Gmail was not connected. You can close this tab and go back to CleanAnalog.");
        text = WebUtility.HtmlEncode(text);
        var html = $"<!doctype html><meta charset=utf-8><title>CleanAnalog</title><body style=\"font:16px 'Segoe UI',sans-serif;margin:60px;color:#222\"><h2>CleanAnalog</h2><p>{text}</p>";
        var bytes = Encoding.UTF8.GetBytes(html);
        var head = Encoding.ASCII.GetBytes($"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {bytes.Length}\r\nConnection: close\r\n\r\n");
        try
        {
            await stream.WriteAsync(head, ct);
            await stream.WriteAsync(bytes, ct);
        }
        catch { }
        return isAnswer ? query : null;
    }

    /// <summary>"GET /?code=…&amp;state=… HTTP/1.1" → the query parameters.</summary>
    public static Dictionary<string, string> ParseRequestLine(string line)
    {
        var result = new Dictionary<string, string>();
        var parts = line.Split(' ');
        if (parts.Length < 2 || parts[0] != "GET") return result;
        var target = parts[1];
        int q = target.IndexOf('?');
        if (q < 0) return result;
        foreach (var pair in target[(q + 1)..].Split('&', StringSplitOptions.RemoveEmptyEntries))
        {
            int eq = pair.IndexOf('=');
            var key = Uri.UnescapeDataString((eq < 0 ? pair : pair[..eq]).Replace('+', ' '));
            var value = eq < 0 ? "" : Uri.UnescapeDataString(pair[(eq + 1)..].Replace('+', ' '));
            result[key] = value;
        }
        return result;
    }

    public void Dispose() { try { _listener.Stop(); } catch { } }
}
