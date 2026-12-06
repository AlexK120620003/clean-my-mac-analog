import Foundation
import Testing
@testable import CleanCoreKit

// Downloads screen: ~/Downloads with sources, installers matched to apps, Mail attachments.

private let home = "/Users/alex"

private func app(_ name: String, version: String? = nil, alternate: [String] = [], cask: String? = nil) -> InstalledApp {
    InstalledApp(url: URL(fileURLWithPath: "/Applications/\(name).app"), bundleID: "com.example.\(name.lowercased())", name: name,
                 alternateNames: alternate, version: version, source: .direct,
                 homebrewCask: cask.map { HomebrewCask(token: $0, installedVersion: nil, appNames: [], zapPaths: []) })
}

@Suite("Installer matching")
struct InstallerMatcherTests {
    let apps = [app("Docker", version: "4.50"), app("Figma"), app("Parallels Desktop"), app("Slack"), app("Google Chrome"),
                app("Visual Studio Code", cask: "visual-studio-code"), app("Archive Utility")]

    @Test func recognisesInstallerFiles() {
        #expect(InstallerMatcher.isInstaller("Docker.dmg"))
        #expect(InstallerMatcher.isInstaller("Tools.PKG"))
        #expect(InstallerMatcher.isInstaller("Xcode_26.1.xip"))
        #expect(!InstallerMatcher.isInstaller("photo.jpg"))
        #expect(!InstallerMatcher.isInstaller(".dmg"))
    }

    @Test func baseNameStopsAtVersionsAndPlatformWords() {
        #expect(InstallerMatcher.baseName("Figma-125.10.dmg") == "figma")
        #expect(InstallerMatcher.baseName("Slack-4.41.105-macOS.dmg") == "slack")
        #expect(InstallerMatcher.baseName("Parallels Desktop.dmg") == "parallelsdesktop")
        #expect(InstallerMatcher.baseName("Docker Desktop Installer.dmg") == "dockerdesktop")
        #expect(InstallerMatcher.baseName("tool_v2.3_arm64.pkg") == "tool")
    }

    @Test func matchesInstalledApps() {
        func match(_ file: String) -> String? { InstallerMatcher.match(file, apps: apps)?.name }
        #expect(match("Docker.dmg") == "Docker")
        #expect(match("Docker Desktop Installer.dmg") == "Docker")
        #expect(match("Figma-125.10.dmg") == "Figma")
        #expect(match("Parallels Desktop.dmg") == "Parallels Desktop")
        #expect(match("Slack-4.41.105-macOS.dmg") == "Slack")
        #expect(match("googlechrome.dmg") == "Google Chrome")
        #expect(match("visual-studio-code.dmg") == "Visual Studio Code")
    }

    @Test func doesNotGuess() {
        func match(_ file: String) -> String? { InstallerMatcher.match(file, apps: apps)?.name }
        #expect(match("Arc-1.80.dmg") == nil)      // "arc" must not hit "Archive Utility"
        #expect(match("Notion-3.2.dmg") == nil)
        #expect(match("SlackBuildTools-Enterprise-Suite.pkg") == nil)
        #expect(match("1.0.dmg") == nil)
    }
}

@Suite("Download sources")
struct DownloadSourceTests {
    @Test func hostFromWhereFroms() {
        #expect(DownloadSource.host(from: ["https://www.docker.com/file.dmg"]) == "docker.com")
        #expect(DownloadSource.host(from: ["https://objects.githubusercontent.com/x", "https://github.com/a/b/releases"]) == "github.com")
        #expect(DownloadSource.host(from: ["https://objects.githubusercontent.com/x"]) == "objects.githubusercontent.com")
        #expect(DownloadSource.host(from: ["message:%3C123@mail%3E", "https://mail.google.com/"]) == "mail.google.com")
        #expect(DownloadSource.host(from: []) == nil)
        #expect(DownloadSource.host(from: ["not a url"]) == nil)
    }
}

@Suite("Downloads scanner")
struct DownloadsScannerTests {
    private func demo() -> (InMemoryFileSystem, DownloadsScanResult) {
        let fs = InMemoryFileSystem(home: home)
        let sources = FakeHome.addDownloads(to: fs)
        fs.addFile("\(home)/Downloads/.DS_Store", size: 10_000)
        fs.addDirectory("\(home)/Downloads/project-export")
        fs.addFile("\(home)/Downloads/project-export/a.bin", size: 5_000_000)
        let result = DownloadsScanner(fileSystem: fs, sources: sources,
                                      installedApps: [app("Docker", version: "4.50"), app("Figma"), app("Parallels Desktop")]).scan()
        return (fs, result)
    }

    @Test func listsTopLevelDownloadsWithSourcesAndInstallers() throws {
        let (_, result) = demo()
        let names = Set(result.downloads.map(\.name))
        #expect(names.contains("Docker.dmg"))
        #expect(names.contains("project-export"))
        #expect(!names.contains(".DS_Store"))
        #expect(!names.contains("Safari Download.download"), "downloads in progress are not offered")
        let docker = try #require(result.downloads.first { $0.name == "Docker.dmg" })
        #expect(docker.kind == .installer)
        #expect(docker.installedApp == "Docker 4.50")
        #expect(docker.source == "desktop.docker.com")
        #expect(docker.item.risk == .safe)
        let arc = try #require(result.installers.first { $0.name == "Arc-1.80.dmg" })
        #expect(arc.installedApp == nil)
        #expect(arc.item.risk == .review)
        let folder = try #require(result.downloads.first { $0.name == "project-export" })
        #expect(folder.item.sizeBytes >= 5_000_000)
        #expect(result.downloads.allSatisfy { !$0.item.selectedByDefault && $0.item.mode == .trash })
        #expect(result.downloads.map(\.item.sizeBytes) == result.downloads.map(\.item.sizeBytes).sorted(by: >))
    }

    @Test func findsMailAttachmentsWithMailboxNames() throws {
        let (_, result) = demo()
        #expect(result.mailAttachments.count == 3)
        #expect(!result.mailUnreadable)
        #expect(!result.mailAttachments.contains { $0.name.hasSuffix(".emlx") }, "message bodies are never listed")
        let report = try #require(result.mailAttachments.first { $0.name == "Quarterly report.xlsx" })
        #expect(report.source == "[Gmail]/All Mail")
        #expect(result.mailAttachments.first { $0.name == "site-photos.zip" }?.source == "INBOX")
        #expect(result.mailAttachments.allSatisfy { $0.item.risk == .review && !$0.item.selectedByDefault })
    }

    @Test func unreadableFoldersAreReportedNotHidden() {
        let fs = InMemoryFileSystem(home: home)
        fs.addDirectory("\(home)/Downloads", readable: false)
        fs.addDirectory("\(home)/Library/Mail", readable: false)
        let result = DownloadsScanner(fileSystem: fs, sources: StaticDownloadSources(), installedApps: []).scan()
        #expect(result.downloadsUnreadable)
        #expect(result.mailUnreadable)
        let missing = DownloadsScanner(fileSystem: InMemoryFileSystem(home: home), sources: StaticDownloadSources(), installedApps: []).scan()
        #expect(!missing.downloadsUnreadable && !missing.mailUnreadable)
        #expect(missing.downloads.isEmpty && missing.mailAttachments.isEmpty)
    }

    @Test func removalPoliciesStayInTheirFolders() {
        let (fs, result) = demo()
        let userFiles = SafetyPolicy.userFiles(fileSystem: fs, exclusions: [])
        for entry in result.downloads {
            #expect(userFiles.check(entry.item.url, mode: .trash).isAllowed, "\(entry.name)")
        }
        let mail = MailAttachmentFinder.policy(home: home, exclusions: [])
        for entry in result.mailAttachments {
            #expect(mail.check(entry.item.url, mode: .trash).isAllowed, "\(entry.name)")
            #expect(!mail.check(entry.item.url, mode: .delete).isAllowed, "Mail attachments go to the Trash only")
            #expect(MailAttachmentFinder.isAttachmentPath(entry.item.url))
        }
        #expect(!mail.check(URL(fileURLWithPath: "\(home)/Library/Mail"), mode: .trash).isAllowed)
        #expect(!mail.check(URL(fileURLWithPath: "\(home)/Library/Caches/x"), mode: .trash).isAllowed)
        #expect(!MailAttachmentFinder.isAttachmentPath(URL(fileURLWithPath: "\(home)/Library/Mail/V10/acct/INBOX.mbox/Info.plist")))
        #expect(!userFiles.check(URL(fileURLWithPath: "\(home)/Library/Mail/V10/x"), mode: .trash).isAllowed)
    }
}

@Suite("Download source from quarantine")
struct QuarantineAttributeTests {
    @Test func readsTheSavingApp() {
        #expect(QuarantineAttribute.app(from: "0083;675312ab;Telegram;8A1B-22") == "Telegram")
        #expect(QuarantineAttribute.app(from: "0081;675312ab;sharingd;") == "AirDrop")
        #expect(QuarantineAttribute.app(from: "0086;675312ab;Microsoft Word;X\n") == "Microsoft Word")
        #expect(QuarantineAttribute.app(from: "0081;675312ab;;X") == nil)
        #expect(QuarantineAttribute.app(from: "garbage") == nil)
    }
}
