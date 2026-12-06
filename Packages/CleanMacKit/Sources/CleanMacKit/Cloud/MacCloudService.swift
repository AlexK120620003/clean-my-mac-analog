import CleanCoreKit
import Darwin
import Foundation

/// `CloudService` on the real folders: `~/Library/Mobile Documents` (iCloud Drive and app
/// folders, plus Desktop and Documents when they sync) and every File Provider folder in
/// `~/Library/CloudStorage`.
///
/// A file kept only in the cloud is an APFS "dataless" file: `lstat` reports its full size and
/// the `SF_DATALESS` flag, and it takes no space. The walk only uses `readdir` and `lstat` and
/// turns dataless materialization off for its thread, so nothing is downloaded by looking.
public struct MacCloudService: CloudService {
    private let home: URL

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    /// `SF_DATALESS` from <sys/stat.h>.
    private static let dataless: UInt32 = 0x4000_0000

    // MARK: Providers

    public func providers() -> [CloudProvider] {
        let fm = FileManager.default
        var result: [CloudProvider] = []
        let mobileDocuments = home.appendingPathComponent("Library/Mobile Documents", isDirectory: true)
        if Self.isDirectory(mobileDocuments.path) {
            var roots = [mobileDocuments]
            // With "Desktop & Documents Folders" on, iCloud Drive lists them as links to the home folders.
            for name in ["Desktop", "Documents"] {
                let link = mobileDocuments.appendingPathComponent("com~apple~CloudDocs/\(name)")
                if let target = try? fm.destinationOfSymbolicLink(atPath: link.path) {
                    let url = URL(fileURLWithPath: target, relativeTo: link.deletingLastPathComponent()).standardizedFileURL
                    if Self.isDirectory(url.path) { roots.append(url) }
                }
            }
            result.append(CloudProvider(id: mobileDocuments.path, kind: .iCloudDrive, name: "iCloud Drive", account: nil, roots: roots))
        }
        let cloudStorage = home.appendingPathComponent("Library/CloudStorage", isDirectory: true)
        for name in ((try? fm.contentsOfDirectory(atPath: cloudStorage.path)) ?? []).sorted() where !name.hasPrefix(".") {
            let url = cloudStorage.appendingPathComponent(name, isDirectory: true)
            guard Self.isDirectory(url.path) else { continue }
            let parsed = CloudProvider.parse(folderName: name)
            result.append(CloudProvider(id: url.path, kind: parsed.kind, name: parsed.name, account: parsed.account, roots: [url]))
        }
        // Dropbox before File Provider keeps a plain folder in the home folder.
        let legacyDropbox = home.appendingPathComponent("Dropbox", isDirectory: true)
        if Self.isDirectory(legacyDropbox.path), fm.fileExists(atPath: legacyDropbox.appendingPathComponent(".dropbox").path) {
            result.append(CloudProvider(id: legacyDropbox.path, kind: .dropbox, name: "Dropbox", account: nil, roots: [legacyDropbox]))
        }
        return result
    }

    /// True for a real directory; a symbolic link is not followed.
    private static func isDirectory(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    // MARK: Scan

    public func scan() -> CloudScan {
        // Belt and braces: with this policy an access that would download a file fails instead.
        let previous = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer { setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, max(previous, 0)) }

        var largest = LargestFiles()
        var folders: [CloudFolderUsage] = []
        for provider in providers() {
            var usage = CloudFolderUsage(provider: provider)
            for (index, root) in provider.roots.enumerated() {
                let listed = Self.walk(root, provider: provider, usage: &usage, largest: &largest)
                if index == 0, !listed { usage.unreadable = true }
            }
            folders.append(usage)
        }
        return CloudScan(folders: folders, largeLocal: largest.sorted, optimizeStorage: Self.optimizeStorage(home: home))
    }

    /// False when the root itself could not be listed.
    private static func walk(_ root: URL, provider: CloudProvider, usage: inout CloudFolderUsage, largest: inout LargestFiles) -> Bool {
        var stack = [root.path]
        var rootListed = false
        while let path = stack.popLast() {
            guard let dir = opendir(path) else { continue }
            if path == root.path { rootListed = true }
            defer { closedir(dir) }
            let fd = dirfd(dir)
            while let entry = readdir(dir) {
                let name = withUnsafePointer(to: &entry.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
                }
                if name == "." || name == ".." { continue }
                var info = stat()
                guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
                let cloudOnly = info.st_flags & dataless != 0
                switch info.st_mode & S_IFMT {
                case S_IFDIR:
                    if cloudOnly { usage.unlistedFolders += 1 } else { stack.append(path + "/" + name) }
                case S_IFREG:
                    let allocated = Int64(info.st_blocks) * 512
                    usage.addFile(logicalSize: Int64(info.st_size), allocatedSize: allocated, cloudOnly: cloudOnly)
                    if !cloudOnly, allocated >= largest.minimumBytes {
                        largest.add(CloudLocalFile(url: URL(fileURLWithPath: path + "/" + name), providerID: provider.id,
                                                   providerName: provider.name, sizeBytes: allocated))
                    }
                default:
                    break
                }
            }
        }
        return rootListed
    }

    /// iCloud Drive > Optimize Mac Storage, as `bird` stores it.
    private static func optimizeStorage(home: URL) -> Bool? {
        let plist = home.appendingPathComponent("Library/Preferences/com.apple.bird.plist")
        guard let values = NSDictionary(contentsOf: plist), let value = values["optimize-storage"] as? NSNumber else { return nil }
        return value.boolValue
    }

    // MARK: Remove download

    public func removeDownload(_ file: CloudLocalFile) throws {
        let path = file.url.standardizedFileURL.path
        let inside = providers().contains { provider in provider.roots.contains { path.hasPrefix($0.path + "/") } }
        guard inside else { throw CloudRemoveError.notInCloudFolder }
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw CloudRemoveError.refused("The file is no longer there.") }
        guard info.st_flags & Self.dataless == 0 else { throw CloudRemoveError.alreadyCloudOnly }
        // iCloud says when a file is not fully uploaded; other providers refuse the request themselves.
        if let values = try? file.url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemIsUploadedKey]),
           values.isUbiquitousItem == true, values.ubiquitousItemIsUploaded == false {
            throw CloudRemoveError.notUploaded
        }
        do {
            try FileManager.default.evictUbiquitousItem(at: file.url)
        } catch {
            throw CloudRemoveError.refused(error.localizedDescription)
        }
        // The File Provider daemon removes the data shortly after accepting the request.
        for _ in 0..<40 {
            if lstat(path, &info) == 0, info.st_flags & Self.dataless != 0 { return }
            usleep(250_000)
        }
        throw CloudRemoveError.stillLocal
    }
}
