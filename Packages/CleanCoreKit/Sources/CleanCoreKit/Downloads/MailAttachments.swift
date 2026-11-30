import Foundation

/// Attachments Mail keeps on disk: `~/Library/Mail/V<n>/<account>/<mailbox>.mbox/<id>/Data/
/// .../Attachments/<message>/<part>/<file>`. For IMAP, iCloud and Exchange accounts these are
/// local copies: Mail downloads them again when the message is opened. Needs Full Disk Access.
public struct MailAttachmentFinder: Sendable {
    public let fileSystem: FileSystem

    public init(fileSystem: FileSystem) {
        self.fileSystem = fileSystem
    }

    public static let categoryID = DownloadEntry.Kind.mailAttachment.rawValue

    /// Mail's own files are skipped; message bodies live in "Messages" folders and are never listed.
    static let skippedFolders: Set<String> = ["Messages", "MailData", "Bundles", "Signatures"]

    /// Returns the attachments (largest first) and whether ~/Library/Mail was unreadable.
    public func find() -> ([DownloadEntry], Bool) {
        let root = URL(fileURLWithPath: DiskPath.join(DiskPath.normalize(fileSystem.homeDirectory.path), "Library/Mail"), isDirectory: true)
        let versions: [URL]
        do {
            versions = try fileSystem.contentsOfDirectory(at: root)
        } catch FileSystemError.notFound(_) {
            return ([], false)
        } catch {
            return ([], true)
        }
        var entries: [DownloadEntry] = []
        var sawUnreadable = false
        // Only the "V<number>" store folders hold mailboxes.
        var stack = versions.filter { url in
            let n = url.lastPathComponent
            return n.hasPrefix("V") && n.dropFirst().allSatisfy(\.isNumber) && n.count > 1
        }
        while let dir = stack.popLast() {
            guard let children = try? fileSystem.contentsOfDirectory(at: dir) else { sawUnreadable = true; continue }
            for child in children {
                let name = child.lastPathComponent
                if Self.skippedFolders.contains(name) || name.hasPrefix(".") { continue }
                guard let info = try? fileSystem.info(at: child), info.isDirectory, !info.isSymlink else { continue }
                if name == "Attachments" {
                    entries += attachments(in: child)
                } else {
                    stack.append(child)
                }
            }
        }
        // The store itself was readable but every mailbox was hidden: same as no access.
        let unreadable = sawUnreadable && entries.isEmpty
        return (entries.sorted { $0.item.sizeBytes > $1.item.sizeBytes }, unreadable)
    }

    /// Every file below an Attachments folder is one attachment.
    func attachments(in folder: URL) -> [DownloadEntry] {
        guard Self.mailbox(of: folder) != nil else { return [] }
        var found: [DownloadEntry] = []
        var stack = [folder]
        while let dir = stack.popLast() {
            guard let children = try? fileSystem.contentsOfDirectory(at: dir) else { continue }
            for child in children where !child.lastPathComponent.hasPrefix(".") {
                guard let info = try? fileSystem.info(at: child), !info.isSymlink else { continue }
                if info.isDirectory, !Self.isPackage(child.lastPathComponent) {
                    stack.append(child)
                    continue
                }
                let size = info.isDirectory ? ((try? fileSystem.allocatedSizeRecursive(at: child)) ?? info.allocatedSize) : info.allocatedSize
                let item = ScanItem(url: child, sizeBytes: size, isDirectory: info.isDirectory, moduleID: .downloads,
                                    categoryID: Self.categoryID, risk: .review, selectedByDefault: false,
                                    reason: "Local copy of a Mail attachment. IMAP, iCloud and Exchange accounts download it again when you open the message. In On My Mac or POP mailboxes it may be the only copy.",
                                    lastUsed: info.modified, mode: .trash)
                found.append(DownloadEntry(item: item, kind: .mailAttachment, source: Self.mailbox(of: child)))
            }
        }
        return found
    }

    /// Mailbox path from the ".mbox" components: ".../[Gmail].mbox/All Mail.mbox/..." -> "[Gmail]/All Mail".
    public static func mailbox(of url: URL) -> String? {
        let boxes = url.pathComponents.filter { $0.hasSuffix(".mbox") }.map { String($0.dropLast(5)) }
        return boxes.isEmpty ? nil : boxes.joined(separator: "/")
    }

    /// Bundles Mail stores as folders (Pages/Keynote documents, .rtfd).
    static func isPackage(_ name: String) -> Bool {
        let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
        return ["pages", "numbers", "key", "rtfd", "app", "bundle"].contains(ext)
    }

    /// Removal policy: Trash only, and only inside ~/Library/Mail (user content).
    public static func policy(home: String, exclusions: [String]) -> SafetyPolicy {
        SafetyPolicy(home: home, allowedRoots: ["~/Library/Mail"], allowsUserContent: true, userExclusions: exclusions)
    }

    /// Defence in depth: an item may be removed only if it sits under an Attachments folder of a mailbox.
    public static func isAttachmentPath(_ url: URL) -> Bool {
        let parts = url.pathComponents
        guard let i = parts.firstIndex(of: "Attachments"), i + 1 < parts.count else { return false }
        return parts.contains { $0.hasSuffix(".mbox") } && parts.contains("Mail") && parts.contains("Library")
    }
}
