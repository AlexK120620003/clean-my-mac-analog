import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// One `<item>` of a Sparkle appcast.
public struct AppcastItem: Sendable, Hashable {
    /// `sparkle:version`: the CFBundleVersion of the update. Sparkle compares this.
    public var version: String?
    /// `sparkle:shortVersionString`: the version users see.
    public var shortVersion: String?
    public var title: String?
    /// `<description>`, HTML stripped to plain text.
    public var notes: String?
    public var releaseNotesURL: URL?
    public var minimumSystemVersion: String?
    public var maximumSystemVersion: String?
    /// `sparkle:channel`. nil is the default channel; anything else (beta, nightly) is opt-in.
    public var channel: String?
    /// `sparkle:os` on the enclosure. nil or "macos".
    public var os: String?

    public init(version: String? = nil, shortVersion: String? = nil, title: String? = nil, notes: String? = nil,
                releaseNotesURL: URL? = nil, minimumSystemVersion: String? = nil, maximumSystemVersion: String? = nil,
                channel: String? = nil, os: String? = nil) {
        self.version = version
        self.shortVersion = shortVersion
        self.title = title
        self.notes = notes
        self.releaseNotesURL = releaseNotesURL
        self.minimumSystemVersion = minimumSystemVersion
        self.maximumSystemVersion = maximumSystemVersion
        self.channel = channel
        self.os = os
    }

    /// What to show: the short version, else the build.
    public var displayVersion: String? { shortVersion ?? version }
}

/// Parses Sparkle appcasts (RSS 2.0 with the `sparkle:` namespace).
///
/// Handles both styles: version attributes on `<enclosure>` (Sparkle 1) and `<sparkle:version>`
/// elements (Sparkle 2). Namespaces are matched by local name, so a feed that binds the Sparkle
/// namespace to another prefix still parses. External entities are never resolved.
public enum AppcastParser {
    /// Feeds bigger than this are not appcasts we want to read.
    public static let maxBytes = 5_000_000
    static let maxItems = 500

    public static func parse(_ data: Data) -> [AppcastItem] {
        guard data.count <= maxBytes else { return [] }
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        _ = parser.parse()
        // A truncated or slightly broken feed still yields the items before the error.
        return delegate.items
    }

    /// The newest item this Mac can install: default channel, macOS, within the system
    /// version limits. `osVersion` is "27.2".
    public static func bestItem(in items: [AppcastItem], osVersion: String) -> AppcastItem? {
        items
            .filter { item in
                guard item.displayVersion != nil else { return false }
                if let channel = item.channel, !channel.isEmpty { return false }
                if let os = item.os?.lowercased(), !os.isEmpty, os != "macos" { return false }
                if let min = item.minimumSystemVersion, VersionComparator.compare(osVersion, min) < 0 { return false }
                if let max = item.maximumSystemVersion, VersionComparator.compare(osVersion, max) > 0 { return false }
                return true
            }
            .max { a, b in VersionComparator.compare(a.version ?? a.shortVersion ?? "", b.version ?? b.shortVersion ?? "") < 0 }
    }

    /// Plain text from release notes HTML: tags removed, entities decoded, whitespace collapsed,
    /// cut at `limit` characters on a word boundary.
    public static func plainText(fromHTML html: String, limit: Int = 280) -> String? {
        let breaking: Set<String> = ["br", "p", "li", "div", "h1", "h2", "h3", "h4", "h5", "tr", "ul", "ol"]
        var text = ""
        var inTag = false
        var nameDone = false
        var tagName = ""
        var skipping: String?
        for ch in html {
            if inTag {
                if ch == ">" {
                    inTag = false
                    let name = tagName.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    let closing = tagName.hasPrefix("/")
                    if let skip = skipping {
                        if closing && name == skip { skipping = nil }
                    } else if !closing && (name == "style" || name == "script") {
                        skipping = name
                    } else if breaking.contains(name) {
                        text.append(" ")
                    }
                } else if ch.isWhitespace {
                    if !tagName.isEmpty { nameDone = true }
                } else if !nameDone && tagName.count < 12 {
                    tagName.append(ch)
                }
            } else if ch == "<" {
                inTag = true
                nameDone = false
                tagName = ""
            } else if skipping == nil {
                text.append(ch)
            }
        }
        let decoded = decodeEntities(text).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !decoded.isEmpty else { return nil }
        guard decoded.count > limit else { return decoded }
        let cut = decoded.prefix(limit)
        let boundary = cut.lastIndex(of: " ") ?? cut.endIndex
        return String(cut[..<boundary]).trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:-")) + "…"
    }

    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var result = s
        for (entity, value) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
                                ("&mdash;", "-"), ("&ndash;", "-"), ("&hellip;", "…"), ("&bull;", "•"), ("&amp;", "&")] {
            result = result.replacingOccurrences(of: entity, with: value)
        }
        return result
    }

    /// Only web links; feeds sometimes carry file or javascript URLs.
    static func webURL(_ string: String?) -> URL? {
        guard let s = string?.trimmingCharacters(in: .whitespacesAndNewlines), let url = URL(string: s),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", url.host != nil else { return nil }
        return url
    }

    static func localName(_ qualified: String) -> String {
        qualified.split(separator: ":").last.map(String.init) ?? qualified
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var items: [AppcastItem] = []
        private var current: AppcastItem?
        private var text = ""
        private var itemDescription: String?

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let name = AppcastParser.localName(elementName)
            text = ""
            if name == "item" && !elementName.contains(":") {
                current = AppcastItem()
                itemDescription = nil
                return
            }
            guard current != nil else { return }
            if name == "enclosure" {
                for (key, value) in attributeDict {
                    switch AppcastParser.localName(key) {
                    case "version": if current?.version == nil { current?.version = value }
                    case "shortVersionString": if current?.shortVersion == nil { current?.shortVersion = value }
                    case "os": current?.os = value
                    case "minimumSystemVersion": if current?.minimumSystemVersion == nil { current?.minimumSystemVersion = value }
                    default: break
                    }
                }
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard current != nil, text.count < 200_000 else { return }
            text += string
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            guard current != nil, text.count < 200_000 else { return }
            text += String(decoding: CDATABlock, as: UTF8.self)
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let name = AppcastParser.localName(elementName)
            let prefixed = elementName.contains(":")
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            defer { text = "" }
            guard current != nil else { return }
            switch name {
            case "item" where !prefixed:
                if var item = current {
                    if let itemDescription, item.notes == nil {
                        item.notes = AppcastParser.plainText(fromHTML: itemDescription)
                    }
                    if items.count < AppcastParser.maxItems { items.append(item) }
                }
                current = nil
            case "version" where prefixed:
                if !value.isEmpty { current?.version = value }
            case "shortVersionString" where prefixed:
                if !value.isEmpty { current?.shortVersion = value }
            case "minimumSystemVersion" where prefixed:
                if !value.isEmpty { current?.minimumSystemVersion = value }
            case "maximumSystemVersion" where prefixed:
                if !value.isEmpty { current?.maximumSystemVersion = value }
            case "channel" where prefixed:
                current?.channel = value
            case "releaseNotesLink" where prefixed, "fullReleaseNotesLink" where prefixed:
                if current?.releaseNotesURL == nil { current?.releaseNotesURL = AppcastParser.webURL(value) }
            case "title" where !prefixed:
                current?.title = value
            case "description" where !prefixed:
                itemDescription = value
            default:
                break
            }
        }
    }
}
