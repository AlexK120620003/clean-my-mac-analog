import Foundation

/// Downloads and Mail fixtures for demo mode and tests. ~/Downloads already holds a few files
/// from the Duplicates demo; this adds installers (matching the demo apps) and Mail attachments.
public extension FakeHome {
    @discardableResult
    static func addDownloads(to fs: InMemoryFileSystem, home: String = "/Users/alex", now: Date = Date()) -> StaticDownloadSources {
        let mb: Int64 = 1_000_000
        var sources: [String: [String]] = [:]
        func file(_ rel: String, _ size: Int64, ageDays: Double, from: [String] = []) {
            let path = home + "/" + rel
            fs.addFile(path, size: size, modified: now.addingTimeInterval(-ageDays * 86_400))
            if !from.isEmpty { sources[path] = from }
        }
        file("Downloads/Docker.dmg", 760 * mb, ageDays: 70, from: ["https://desktop.docker.com/mac/main/arm64/Docker.dmg", "https://www.docker.com/"])
        file("Downloads/Figma-125.10.dmg", 310 * mb, ageDays: 30, from: ["https://desktop.figma.com/mac-arm/Figma-125.10.dmg"])
        file("Downloads/Parallels Desktop.dmg", 420 * mb, ageDays: 120, from: ["https://download.parallels.com/desktop/Parallels Desktop.dmg"])
        file("Downloads/Arc-1.80.dmg", 230 * mb, ageDays: 15, from: ["https://releases.arc.net/Arc-1.80.dmg"])
        file("Downloads/Statement_October.pdf", 3 * mb, ageDays: 28, from: ["https://mail.google.com/mail/u/0/"])
        file("Downloads/Safari Download.download", 50 * mb, ageDays: 0)

        let store = "Library/Mail/V10/5A1B2C3D-0000-4000-8000-000000000001"
        file("\(store)/INBOX.mbox/1F2E/Data/4/2/Attachments/24210/2/Diploma_feedback.pdf", 6 * mb, ageDays: 35)
        file("\(store)/INBOX.mbox/1F2E/Data/4/2/Attachments/24388/3/site-photos.zip", 180 * mb, ageDays: 95)
        file("\(store)/INBOX.mbox/1F2E/Data/4/2/Messages/24210.partial.emlx", 1 * mb, ageDays: 35)
        file("\(store)/[Gmail].mbox/All Mail.mbox/7C8D/Data/9/Attachments/9911/2/Quarterly report.xlsx", 14 * mb, ageDays: 210)
        return StaticDownloadSources(sources)
    }
}
