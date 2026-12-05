import AppKit
import CleanCoreKit
import CryptoKit
import Foundation
import Network
import Security

/// The OAuth client the user created in their own Google Cloud project (type "Desktop app").
public struct GoogleOAuthClient: Codable, Sendable, Equatable {
    public let clientID: String
    public let clientSecret: String

    public init(clientID: String, clientSecret: String) {
        self.clientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.clientSecret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var looksValid: Bool { clientID.hasSuffix(".apps.googleusercontent.com") && !clientSecret.isEmpty }
}

public enum GoogleAuthError: Error, LocalizedError, Equatable {
    case noClient
    case notSignedIn
    /// Google refused the refresh token: 7 days passed in Testing mode, or access was revoked.
    case signInExpired
    case cancelled
    case denied(String)
    case timedOut
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .noClient: "Add your Google OAuth client first."
        case .notSignedIn: "Connect Gmail first."
        case .signInExpired: "Google ended the sign-in. While your Google Cloud project is in Testing, this happens every 7 days. Connect again."
        case .cancelled: "Sign-in was cancelled."
        case let .denied(reason): reason == "access_denied" ? "Access was not granted in the browser." : "Google refused the sign-in: \(reason)."
        case .timedOut: "No answer from the browser within 5 minutes."
        case let .failed(message): message
        }
    }
}

/// Keychain items for Email Cleanup (generic passwords, this Mac only).
public enum EmailKeychain {
    static let service = "dev.alex.CleanAnalog.gmail"

    public static func read(_ account: String) -> Data? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    public static func write(_ data: Data, _ account: String) {
        let match: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        if SecItemUpdate(match as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecItemNotFound {
            var add = match
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    public static func delete(_ account: String) {
        let match: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(match as CFDictionary)
    }
}

/// Google sign-in for a desktop app: PKCE, the system browser, and a one-shot HTTP listener on 127.0.0.1
/// for the redirect (Google's "loopback IP address" flow). Tokens live in the Keychain.
public actor GoogleAuth: AccessTokenProvider {
    public static let scope = "https://www.googleapis.com/auth/gmail.modify"
    static let authURL = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    static let tokenURL = URL(string: "https://oauth2.googleapis.com/token")!
    static let revokeURL = URL(string: "https://oauth2.googleapis.com/revoke")!
    static let clientKey = "oauth-client"
    static let refreshKey = "refresh-token"

    private var accessToken: String?
    private var expiresAt = Date.distantPast
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    // MARK: Stored state

    public nonisolated static func storedClient() -> GoogleOAuthClient? {
        EmailKeychain.read(clientKey).flatMap { try? JSONDecoder().decode(GoogleOAuthClient.self, from: $0) }
    }

    public nonisolated static func saveClient(_ client: GoogleOAuthClient) {
        if let data = try? JSONEncoder().encode(client) { EmailKeychain.write(data, clientKey) }
    }

    public nonisolated static var hasRefreshToken: Bool { EmailKeychain.read(refreshKey) != nil }

    // MARK: Sign in

    /// Opens Google's consent page in the default browser and waits for the redirect.
    public func signIn() async throws {
        guard let client = Self.storedClient() else { throw GoogleAuthError.noClient }
        let verifier = Self.randomURLSafe(64)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let state = Self.randomURLSafe(24)
        let listener = try await LoopbackListener.start()
        defer { listener.stop() }
        let redirect = "http://127.0.0.1:\(listener.port)"

        var components = URLComponents(url: Self.authURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            .init(name: "client_id", value: client.clientID),
            .init(name: "redirect_uri", value: redirect),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: Self.scope),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state),
            .init(name: "access_type", value: "offline"),
            // Without consent Google skips the refresh token on a second sign-in.
            .init(name: "prompt", value: "consent"),
        ]
        let url = components.url!
        await MainActor.run { _ = NSWorkspace.shared.open(url) }

        let query = try await listener.waitForRedirect(timeout: 300)
        if let error = query["error"] { throw GoogleAuthError.denied(error) }
        guard query["state"] == state else { throw GoogleAuthError.failed("The browser answer did not match this sign-in. Try again.") }
        guard let code = query["code"] else { throw GoogleAuthError.failed("Google sent no authorization code.") }
        let granted = query["scope"] ?? ""
        if !granted.isEmpty, !granted.contains("gmail.modify") {
            throw GoogleAuthError.failed("Gmail access was not granted. Tick the Gmail box on Google's consent page.")
        }

        let json = try await tokenRequest([
            "code": code, "code_verifier": verifier, "redirect_uri": redirect, "grant_type": "authorization_code",
            "client_id": client.clientID, "client_secret": client.clientSecret,
        ])
        guard let refresh = json["refresh_token"] as? String else { throw GoogleAuthError.failed("Google sent no refresh token.") }
        EmailKeychain.write(Data(refresh.utf8), Self.refreshKey)
        store(json)
    }

    /// Revokes the token at Google (best effort) and forgets it here.
    public func signOut() async {
        if let refresh = EmailKeychain.read(Self.refreshKey).map({ String(decoding: $0, as: UTF8.self) }) {
            var request = URLRequest(url: Self.revokeURL)
            request.httpMethod = "POST"
            request.httpBody = Self.form(["token": refresh])
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            _ = try? await session.data(for: request)
        }
        EmailKeychain.delete(Self.refreshKey)
        accessToken = nil
        expiresAt = .distantPast
    }

    // MARK: Tokens

    public func accessToken(forceRefresh: Bool) async throws -> String {
        if !forceRefresh, let accessToken, expiresAt.timeIntervalSinceNow > 60 { return accessToken }
        guard let client = Self.storedClient() else { throw GoogleAuthError.noClient }
        guard let refresh = EmailKeychain.read(Self.refreshKey).map({ String(decoding: $0, as: UTF8.self) }) else {
            throw GoogleAuthError.notSignedIn
        }
        do {
            let json = try await tokenRequest(["refresh_token": refresh, "grant_type": "refresh_token",
                                               "client_id": client.clientID, "client_secret": client.clientSecret])
            store(json)
        } catch GoogleAuthError.denied("invalid_grant") {
            EmailKeychain.delete(Self.refreshKey)
            throw GoogleAuthError.signInExpired
        }
        guard let accessToken else { throw GoogleAuthError.failed("Google sent no access token.") }
        return accessToken
    }

    private func store(_ json: [String: Any]) {
        accessToken = json["access_token"] as? String
        expiresAt = Date().addingTimeInterval(TimeInterval(json["expires_in"] as? Int ?? 3600))
    }

    private func tokenRequest(_ fields: [String: String]) async throws -> [String: Any] {
        var request = URLRequest(url: Self.tokenURL)
        request.httpMethod = "POST"
        request.httpBody = Self.form(fields)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await session.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            let error = json["error"] as? String ?? "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)"
            if error == "invalid_client" { throw GoogleAuthError.failed("Google does not know this client ID and secret. Check them in the setup steps.") }
            throw GoogleAuthError.denied(error)
        }
        return json
    }

    static func form(_ fields: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return Data(fields.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&").utf8)
    }

    static func randomURLSafe(_ bytes: Int) -> String {
        var data = Data(count: bytes)
        _ = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, bytes, $0.baseAddress!) }
        return data.base64URL
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// Accepts one HTTP GET on 127.0.0.1, hands back its query, answers with a short page.
final class LoopbackListener: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "dev.alex.CleanAnalog.oauth-loopback")
    private let lock = NSLock()
    private var continuation: CheckedContinuation<[String: String], Error>?
    private var finished = false
    private(set) var port: UInt16 = 0

    private init(listener: NWListener) {
        self.listener = listener
    }

    static func start() async throws -> LoopbackListener {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        parameters.allowLocalEndpointReuse = true
        let me = LoopbackListener(listener: try NWListener(using: parameters))
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, Error>) in
            let once = Once()
            me.listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    me.port = me.listener.port?.rawValue ?? 0
                    if once.fire() { ready.resume() }
                case let .failed(error):
                    if once.fire() { ready.resume(throwing: error) }
                    me.finish(.failure(error))
                default: break
                }
            }
            me.listener.newConnectionHandler = { [weak me] connection in me?.handle(connection) }
            me.listener.start(queue: me.queue)
        }
        return me
    }

    func waitForRedirect(timeout: TimeInterval) async throws -> [String: String] {
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.finish(.failure(GoogleAuthError.timedOut)) }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock {
                    if finished { continuation.resume(throwing: GoogleAuthError.cancelled) } else { self.continuation = continuation }
                }
            }
        } onCancel: { [weak self] in
            self?.finish(.failure(GoogleAuthError.cancelled))
        }
    }

    func stop() {
        listener.cancel()
    }

    private func finish(_ result: Result<[String: String], Error>) {
        let pending: CheckedContinuation<[String: String], Error>? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            defer { continuation = nil }
            return continuation
        }
        pending?.resume(with: result)
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let self else { return }
            let request = String(decoding: data ?? Data(), as: UTF8.self)
            // "GET /?code=…&state=… HTTP/1.1"
            let target = request.split(separator: "\r\n").first?.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            let items = URLComponents(string: "http://127.0.0.1\(target)")?.queryItems ?? []
            var query: [String: String] = [:]
            for item in items { query[item.name] = item.value ?? "" }
            let isAnswer = query["code"] != nil || query["error"] != nil
            let text = !isAnswer ? "Waiting for Google…" : query["error"] == nil
                ? "CleanAnalog is connected to Gmail. You can close this tab and go back to the app."
                : "Gmail was not connected. You can close this tab and go back to CleanAnalog."
            let html = "<!doctype html><meta charset=utf-8><title>CleanAnalog</title><body style=\"font:16px -apple-system;margin:60px;color:#222\"><h2>CleanAnalog</h2><p>\(text)</p>"
            let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            if isAnswer { self.finish(.success(query)) }
        }
    }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func fire() -> Bool { lock.withLock { defer { done = true }; return !done } }
}

/// URLSession transport. `followRedirects: false` for unsubscribe POSTs (RFC 8058: no cookies, no hops).
public final class URLSessionTransport: NSObject, HTTPTransport, URLSessionTaskDelegate, @unchecked Sendable {
    private let followRedirects: Bool
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 60
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    public init(followRedirects: Bool = true) {
        self.followRedirects = followRedirects
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GmailError.badResponse("not HTTP") }
        return (data, http)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest) async -> URLRequest? {
        followRedirects ? request : nil
    }
}

public extension GmailEmailService {
    /// The live service: Gmail API with the tokens from `auth`.
    static func live(auth: GoogleAuth) -> GmailEmailService {
        GmailEmailService(client: GmailClient(transport: URLSessionTransport(), tokens: auth),
                          web: URLSessionTransport(followRedirects: false))
    }
}
