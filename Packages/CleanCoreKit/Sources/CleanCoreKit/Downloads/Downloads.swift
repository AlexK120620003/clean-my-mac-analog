import Foundation

/// One row on the Downloads screen: a file in ~/Downloads, an installer, or a Mail attachment.
public struct DownloadEntry: Identifiable, Sendable, Hashable {
    public enum Kind: String, Sendable, CaseIterable {
        case download, installer, mailAttachment
    }

    public let item: ScanItem
    public let kind: Kind
    /// Downloads: host the file came from ("github.com"). Mail: the mailbox ("INBOX").
    public let source: String?
    /// Installers: the installed app it belongs to, with its version ("Docker 4.50").
    public let installedApp: String?

    public var id: String { item.id }
    public var name: String { item.url.lastPathComponent }
    public var date: Date? { item.lastUsed }

    public init(item: ScanItem, kind: Kind, source: String?, installedApp: String? = nil) {
        self.item = item
        self.kind = kind
        self.source = source
        self.installedApp = installedApp
    }
}

/// Where a downloaded file came from. On macOS this is the `kMDItemWhereFroms` extended
/// attribute that browsers and Mail write; elsewhere (tests, demo) it is a lookup table.
public protocol DownloadSourceReader: Sendable {
    /// Download URL first, then the page it was linked from. Empty when unknown.
    func whereFroms(for url: URL) -> [String]
    /// App that saved the file ("Telegram", "AirDrop"), from the quarantine attribute macOS
    /// writes on files received from outside. nil when unknown.
    func savingApp(for url: URL) -> String?
}

public extension DownloadSourceReader {
    func savingApp(for url: URL) -> String? { nil }
}

/// The `com.apple.quarantine` attribute: "0083;5f3c1a2b;Telegram;UUID" (flags; time; app; event id).
public enum QuarantineAttribute {
    public static func app(from value: String) -> String? {
        let fields = value.split(separator: ";", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard fields.count >= 3, !fields[2].isEmpty else { return nil }
        switch fields[2] {
        case "sharingd": return "AirDrop"
        case "com.apple.Safari": return "Safari"
        default: return fields[2]
        }
    }
}

public struct StaticDownloadSources: DownloadSourceReader {
    public let byPath: [String: [String]]
    public init(_ byPath: [String: [String]] = [:]) { self.byPath = byPath }
    public func whereFroms(for url: URL) -> [String] { byPath[url.path] ?? [] }
}

public struct DownloadsScanResult: Sendable {
    public let downloads: [DownloadEntry]
    public let mailAttachments: [DownloadEntry]
    /// ~/Downloads could not be listed (Files and Folders permission refused).
    public let downloadsUnreadable: Bool
    /// ~/Library/Mail could not be listed: Mail data needs Full Disk Access.
    public let mailUnreadable: Bool
    public let finishedAt: Date

    public init(downloads: [DownloadEntry], mailAttachments: [DownloadEntry], downloadsUnreadable: Bool, mailUnreadable: Bool, finishedAt: Date = Date()) {
        self.downloads = downloads
        self.mailAttachments = mailAttachments
        self.downloadsUnreadable = downloadsUnreadable
        self.mailUnreadable = mailUnreadable
        self.finishedAt = finishedAt
    }

    public var installers: [DownloadEntry] { downloads.filter { $0.kind == .installer } }
}

/// Reads ~/Downloads (top level: every file or folder you downloaded is one row) and the
/// attachments Mail keeps under ~/Library/Mail. Read-only and synchronous; callers run it
/// off the main thread. Nothing is pre-selected: these are the user's own files.
public struct DownloadsScanner: Sendable {
    public let fileSystem: FileSystem
    public let sources: DownloadSourceReader
    public let installedApps: [InstalledApp]

    public init(fileSystem: FileSystem, sources: DownloadSourceReader, installedApps: [InstalledApp]) {
        self.fileSystem = fileSystem
        self.sources = sources
        self.installedApps = installedApps
    }

    var home: String { DiskPath.normalize(fileSystem.homeDirectory.path) }

    public func scan(includeMail: Bool = true) -> DownloadsScanResult {
        let (downloads, downloadsUnreadable) = scanDownloads()
        let (mail, mailUnreadable) = includeMail ? MailAttachmentFinder(fileSystem: fileSystem).find() : ([], false)
        return DownloadsScanResult(downloads: downloads, mailAttachments: mail,
                                   downloadsUnreadable: downloadsUnreadable, mailUnreadable: mailUnreadable)
    }

    /// Names Safari, Chrome and Firefox use for downloads still in progress, and Finder files.
    static func isSkipped(_ name: String) -> Bool {
        if name.hasPrefix(".") { return true }
        let lower = name.lowercased()
        return [".download", ".crdownload", ".part", ".partial"].contains { lower.hasSuffix($0) }
    }

    func scanDownloads() -> ([DownloadEntry], Bool) {
        let folder = URL(fileURLWithPath: DiskPath.join(home, "Downloads"), isDirectory: true)
        let children: [URL]
        do {
            children = try fileSystem.contentsOfDirectory(at: folder)
        } catch FileSystemError.notFound(_) {
            return ([], false)
        } catch {
            return ([], true)
        }
        let entries = children.compactMap { url -> DownloadEntry? in
            guard !Self.isSkipped(url.lastPathComponent), let info = try? fileSystem.info(at: url), !info.isSymlink else { return nil }
            let size = info.isDirectory ? ((try? fileSystem.allocatedSizeRecursive(at: url)) ?? info.allocatedSize) : info.allocatedSize
            let isInstaller = InstallerMatcher.isInstaller(url.lastPathComponent)
            let app = isInstaller ? InstallerMatcher.match(url.lastPathComponent, apps: installedApps) : nil
            // The website when the browser recorded one, else the app that saved the file.
            let host = DownloadSource.host(from: sources.whereFroms(for: url))
            let savedBy = host == nil ? sources.savingApp(for: url) : nil
            let source = host ?? savedBy
            let reason: String
            if let app {
                reason = "Installer for \(app.name), which is already installed. You can download it again if needed."
            } else if isInstaller {
                reason = "Installer for an app that is not in Applications. Keep it if you still plan to install it."
            } else {
                reason = host.map { "Downloaded from \($0)." } ?? savedBy.map { "Saved by \($0)." } ?? "In your Downloads folder."
            }
            let item = ScanItem(url: url, sizeBytes: size, isDirectory: info.isDirectory, moduleID: .downloads,
                                categoryID: isInstaller ? DownloadEntry.Kind.installer.rawValue : DownloadEntry.Kind.download.rawValue,
                                risk: app != nil ? .safe : .review, selectedByDefault: false, reason: reason,
                                lastUsed: info.modified, mode: .trash)
            return DownloadEntry(item: item, kind: isInstaller ? .installer : .download, source: source,
                                 installedApp: app.map { a in a.version.map { "\(a.name) \($0)" } ?? a.name })
        }
        return (entries.sorted { $0.item.sizeBytes > $1.item.sizeBytes }, false)
    }
}

public enum DownloadSource {
    /// "https://objects.githubusercontent.com/..." -> "githubusercontent.com"; "www." is dropped.
    /// The first entry is the file URL, the second the referring page; a referrer on a real site
    /// says more than a CDN host, so it wins when both are web URLs.
    public static func host(from whereFroms: [String]) -> String? {
        let hosts = whereFroms.compactMap(host(of:))
        guard let first = hosts.first else { return nil }
        if hosts.count > 1, isCDN(first) { return hosts[1] }
        return first
    }

    static func host(of string: String) -> String? {
        guard let url = URL(string: string), let scheme = url.scheme?.lowercased(), ["http", "https", "ftp"].contains(scheme),
              var host = url.host?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    static func isCDN(_ host: String) -> Bool {
        ["githubusercontent.com", "cloudfront.net", "akamaized.net", "googleusercontent.com", "amazonaws.com",
         "fastly.net", "r2.dev", "cdn."].contains { host.hasSuffix($0) || host.hasPrefix($0) }
    }
}

/// Matches an installer file name to an installed app: "Slack-4.41.105-macOS.dmg" -> Slack,
/// "googlechrome.dmg" -> Google Chrome. Conservative: a wrong "already installed" would invite
/// deleting an installer the user still needs, so only clear name matches count.
public enum InstallerMatcher {
    public static let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg", "xip"]

    public static func isInstaller(_ fileName: String) -> Bool {
        guard let dot = fileName.lastIndex(of: "."), dot != fileName.startIndex else { return false }
        return installerExtensions.contains(fileName[fileName.index(after: dot)...].lowercased())
    }

    /// Words that follow the app name in installer names and never belong to it.
    static let noise: Set<String> = ["mac", "macos", "osx", "darwin", "universal", "arm64", "aarch64", "x64", "x86", "amd64",
                                     "intel", "apple", "silicon", "installer", "install", "setup", "latest", "release", "stable",
                                     "beta", "signed", "x86_64"]

    /// Lowercase letters and digits of the app-name part: stops at the first version-like or
    /// platform word. "Figma-125.10.dmg" -> "figma", "Parallels Desktop.dmg" -> "parallelsdesktop".
    public static func baseName(_ fileName: String) -> String {
        var name = fileName
        if let dot = name.lastIndex(of: "."), dot != name.startIndex { name = String(name[..<dot]) }
        let words = name.split(whereSeparator: { " -_.()[]+".contains($0) })
        var kept: [String] = []
        for word in words {
            let w = word.lowercased()
            if noise.contains(w) || w.first?.isNumber == true || (w.first == "v" && w.dropFirst().first?.isNumber == true) { break }
            kept.append(w)
        }
        return normalize(kept.joined())
    }

    static func normalize(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && $0.isASCII }.map(Character.init))
    }

    public static func match(_ fileName: String, apps: [InstalledApp]) -> InstalledApp? {
        let base = baseName(fileName)
        guard base.count >= 3 else { return nil }
        var best: (app: InstalledApp, score: Int)?
        for app in apps where !app.isProtected {
            for candidate in [app.name] + app.alternateNames + [app.homebrewCask?.token].compactMap({ $0 }) {
                let n = normalize(candidate)
                guard n.count >= 3 else { continue }
                // Exact, or the installer adds a short suffix ("dockerdesktop" for Docker).
                let score: Int
                if n == base { score = 3 }
                else if base.hasPrefix(n), n.count >= 4, base.count - n.count <= 8 { score = 2 }
                else if n.hasPrefix(base), base.count >= 5, n.count - base.count <= 8 { score = 1 }
                else { continue }
                if score > (best?.score ?? 0) { best = (app, score) }
            }
        }
        return best?.app
    }
}
