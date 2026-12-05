import Foundation

/// How a sender can be unsubscribed from, read from `List-Unsubscribe` (RFC 2369)
/// and `List-Unsubscribe-Post` (RFC 8058).
public struct UnsubscribeOptions: Sendable, Hashable, Codable {
    /// HTTPS links from the header, in header order.
    public let webURLs: [URL]
    /// `mailto:` links from the header, in header order.
    public let mailtoURLs: [URL]
    /// The sender accepts a one-click POST to the first HTTPS link: no page to visit, no email to send.
    public let oneClick: Bool

    public init(webURLs: [URL], mailtoURLs: [URL], oneClick: Bool) {
        self.webURLs = webURLs
        self.mailtoURLs = mailtoURLs
        self.oneClick = oneClick && !webURLs.isEmpty
    }

    /// Parses `<https://…>, <mailto:…>`. Plain `http:` links are kept as web links (opened in the browser)
    /// but never used for one-click: RFC 8058 requires HTTPS for the POST.
    public init(header: String, oneClickPost: Bool) {
        var web: [URL] = []
        var mail: [URL] = []
        var secure = false
        for entry in Self.bracketed(header) {
            guard let url = URL(string: entry), let scheme = url.scheme?.lowercased() else { continue }
            switch scheme {
            case "https":
                web.append(url)
                if web.count == 1 { secure = true }
            case "http":
                web.append(url)
            case "mailto":
                mail.append(url)
            default:
                continue
            }
        }
        self.init(webURLs: web, mailtoURLs: mail, oneClick: oneClickPost && secure)
    }

    public var isEmpty: Bool { webURLs.isEmpty && mailtoURLs.isEmpty }

    /// The link the one-click POST goes to.
    public var oneClickURL: URL? { oneClick ? webURLs.first : nil }

    public enum Method: String, Sendable, Codable { case oneClick, web, mail }

    /// What "Unsubscribe" will do: POST by itself, or open a page or a prepared email for the user to finish.
    public var method: Method {
        if oneClick { return .oneClick }
        if !webURLs.isEmpty { return .web }
        return .mail
    }

    /// Angle-bracketed entries; whitespace and line folding inside them is removed.
    static func bracketed(_ header: String) -> [String] {
        var result: [String] = []
        var current: String?
        for ch in header {
            switch ch {
            case "<": current = ""
            case ">":
                if let value = current { result.append(value.filter { !$0.isWhitespace }) }
                current = nil
            default:
                if current != nil { current!.append(ch) }
            }
        }
        return result
    }
}

/// Parses a From header value such as `"Shop, Inc." <news@shop.com>` or `news@shop.com (Shop)`.
public enum EmailAddressParser {
    public static func parse(_ value: String) -> (name: String, email: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if let open = trimmed.lastIndex(of: "<"), let close = trimmed.lastIndex(of: ">"), open < close {
            let email = String(trimmed[trimmed.index(after: open)..<close]).trimmingCharacters(in: .whitespaces).lowercased()
            var name = String(trimmed[..<open]).trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("\""), name.hasSuffix("\""), name.count >= 2 { name = String(name.dropFirst().dropLast()) }
            name = name.replacingOccurrences(of: "\\\"", with: "\"")
            return (name.isEmpty ? email : name, email)
        }
        // `addr (Comment)` form.
        if let paren = trimmed.firstIndex(of: "("), trimmed.hasSuffix(")") {
            let email = String(trimmed[..<paren]).trimmingCharacters(in: .whitespaces).lowercased()
            let name = String(trimmed[trimmed.index(after: paren)..<trimmed.index(before: trimmed.endIndex)])
            return (name.isEmpty ? email : name, email)
        }
        let email = trimmed.lowercased()
        return (email, email.contains("@") ? email : "")
    }

    /// `news@mail.shop.com` → `shop.com`. Good enough for display, not a public-suffix lookup.
    public static func domain(of email: String) -> String {
        guard let at = email.lastIndex(of: "@") else { return email }
        let host = email[email.index(after: at)...].split(separator: ".")
        guard host.count > 2 else { return host.joined(separator: ".") }
        // Keep three parts for two-letter country second levels (shop.co.uk).
        let last2 = host.suffix(2)
        if last2.first.map({ $0.count <= 3 && ["co", "com", "org", "net", "ac", "gov"].contains(String($0)) }) == true {
            return host.suffix(3).joined(separator: ".")
        }
        return last2.joined(separator: ".")
    }
}
