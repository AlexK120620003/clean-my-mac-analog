import Foundation

// Cloud screen: synced folders on this Mac (iCloud Drive, File Provider folders in
// ~/Library/CloudStorage), how much of each is downloaded, and the largest downloaded files.
// Pure data here; CleanMacKit walks the folders and asks macOS to remove a download.

public enum CloudProviderKind: String, Sendable, Hashable {
    case iCloudDrive, googleDrive, oneDrive, dropbox, box, other
}

/// One cloud folder set on this Mac ("iCloud Drive", "Google Drive – name@gmail.com").
public struct CloudProvider: Sendable, Hashable, Identifiable {
    public let id: String
    public let kind: CloudProviderKind
    public let name: String
    /// Account or domain part of the folder name ("name@gmail.com", "Personal"), if any.
    public let account: String?
    /// Folders that belong to it. iCloud Drive can have three: Mobile Documents, Desktop, Documents.
    public let roots: [URL]

    public init(id: String, kind: CloudProviderKind, name: String, account: String?, roots: [URL]) {
        self.id = id
        self.kind = kind
        self.name = name
        self.account = account
        self.roots = roots
    }

    /// Reads a `~/Library/CloudStorage` folder name: "GoogleDrive-name@gmail.com", "OneDrive-Personal", "Dropbox".
    public static func parse(folderName: String) -> (kind: CloudProviderKind, name: String, account: String?) {
        let parts = folderName.split(separator: "-", maxSplits: 1).map(String.init)
        let head = parts.first ?? folderName
        var account = parts.count > 1 ? parts[1] : nil
        let known: [(String, CloudProviderKind, String)] = [
            ("GoogleDrive", .googleDrive, "Google Drive"), ("OneDrive", .oneDrive, "OneDrive"),
            ("Dropbox", .dropbox, "Dropbox"), ("Box", .box, "Box"),
        ]
        guard let match = known.first(where: { $0.0.caseInsensitiveCompare(head) == .orderedSame }) else {
            return (.other, spaced(head), account)
        }
        // "Box-Box" repeats the name instead of naming an account.
        if account?.caseInsensitiveCompare(head) == .orderedSame { account = nil }
        return (match.1, match.2, account)
    }

    /// "ProtonDrive" -> "Proton Drive".
    private static func spaced(_ text: String) -> String {
        var result = ""
        for (i, ch) in text.enumerated() {
            if i > 0, ch.isUppercase, let last = result.last, last.isLowercase { result.append(" ") }
            result.append(ch)
        }
        return result
    }
}

/// What a walk of one provider's folders found.
public struct CloudFolderUsage: Sendable, Equatable, Identifiable {
    public let provider: CloudProvider
    /// Space downloaded files take on this Mac (allocated size).
    public var localBytes: Int64 = 0
    /// Size of files that are kept only in the cloud (they take no space here).
    public var cloudOnlyBytes: Int64 = 0
    public var localFiles = 0
    public var cloudOnlyFiles = 0
    /// Folders macOS has not downloaded a listing for; what is inside is unknown without going online.
    public var unlistedFolders = 0
    /// macOS refused to list the folder (privacy protection).
    public var unreadable = false

    public var id: String { provider.id }
    /// Everything the listing shows: downloaded plus cloud-only.
    public var totalBytes: Int64 { localBytes + cloudOnlyBytes }
    public var isEmpty: Bool { localFiles == 0 && cloudOnlyFiles == 0 && unlistedFolders == 0 }

    public init(provider: CloudProvider) {
        self.provider = provider
    }

    public mutating func addFile(logicalSize: Int64, allocatedSize: Int64, cloudOnly: Bool) {
        if cloudOnly {
            cloudOnlyFiles += 1
            cloudOnlyBytes += max(0, logicalSize)
        } else {
            localFiles += 1
            localBytes += max(0, allocatedSize)
        }
    }
}

/// A downloaded file inside a cloud folder.
public struct CloudLocalFile: Sendable, Hashable, Identifiable {
    public let url: URL
    public let providerID: String
    public let providerName: String
    /// Space it takes on this Mac.
    public let sizeBytes: Int64

    public var id: String { url.path }
    public var name: String { url.lastPathComponent }

    public init(url: URL, providerID: String, providerName: String, sizeBytes: Int64) {
        self.url = url
        self.providerID = providerID
        self.providerName = providerName
        self.sizeBytes = sizeBytes
    }
}

public struct CloudScan: Sendable, Equatable {
    public var folders: [CloudFolderUsage]
    /// Largest downloaded files, largest first.
    public var largeLocal: [CloudLocalFile]
    /// iCloud "Optimize Mac Storage"; nil when unknown.
    public var optimizeStorage: Bool?
    public var date: Date

    public init(folders: [CloudFolderUsage], largeLocal: [CloudLocalFile], optimizeStorage: Bool?, date: Date = Date()) {
        self.folders = folders
        self.largeLocal = largeLocal
        self.optimizeStorage = optimizeStorage
        self.date = date
    }

    public var localBytes: Int64 { folders.reduce(0) { $0 + $1.localBytes } }
    public var needsAccess: Bool { folders.contains(where: \.unreadable) }

    /// After a download was removed: the file leaves the list and its bytes move to "cloud only".
    public mutating func markRemoved(_ file: CloudLocalFile) {
        largeLocal.removeAll { $0.id == file.id }
        guard let i = folders.firstIndex(where: { $0.id == file.providerID }) else { return }
        folders[i].localBytes = max(0, folders[i].localBytes - file.sizeBytes)
        folders[i].localFiles = max(0, folders[i].localFiles - 1)
        folders[i].cloudOnlyBytes += file.sizeBytes
        folders[i].cloudOnlyFiles += 1
    }
}

/// Keeps the largest files seen, without holding every file of a big folder in memory.
public struct LargestFiles: Sendable {
    public let limit: Int
    public let minimumBytes: Int64
    private var files: [CloudLocalFile] = []

    public init(limit: Int = 100, minimumBytes: Int64 = 20_000_000) {
        self.limit = limit
        self.minimumBytes = minimumBytes
    }

    public mutating func add(_ file: CloudLocalFile) {
        guard file.sizeBytes >= minimumBytes else { return }
        files.append(file)
        if files.count > limit * 4 { trim() }
    }

    private mutating func trim() {
        files.sort { $0.sizeBytes != $1.sizeBytes ? $0.sizeBytes > $1.sizeBytes : $0.url.path < $1.url.path }
        if files.count > limit { files.removeLast(files.count - limit) }
    }

    public var sorted: [CloudLocalFile] {
        var copy = self
        copy.trim()
        return copy.files
    }
}

public enum CloudRemoveError: Error, Equatable, Sendable, CustomStringConvertible {
    case notInCloudFolder
    case alreadyCloudOnly
    case notUploaded
    case refused(String)
    case stillLocal

    public var description: String {
        switch self {
        case .notInCloudFolder: "This file is not inside a cloud folder."
        case .alreadyCloudOnly: "The download was already removed."
        case .notUploaded: "The file has not finished uploading, so the copy on this Mac is the only complete one. Nothing changed."
        case .refused(let message): "macOS did not remove the download: \(message)"
        case .stillLocal: "macOS accepted the request but the file is still downloaded. Try Remove Download in Finder."
        }
    }
}

/// Cloud folders on this Mac. Calls block: use them off the main actor.
public protocol CloudService: Sendable {
    /// Walks the cloud folders without downloading anything.
    func scan() -> CloudScan
    /// Asks macOS to drop the local copy of a downloaded file. The file stays in the cloud and
    /// in the folder listing, and downloads again when opened.
    func removeDownload(_ file: CloudLocalFile) throws
}

/// Demo data mode: the sample folders from the design brief. Removing a download changes nothing real.
public struct DemoCloudService: CloudService {
    public init() {}

    public func scan() -> CloudScan {
        func gb(_ value: Double) -> Int64 { Int64(value * 1e9) }
        func provider(_ kind: CloudProviderKind, _ name: String, _ account: String?) -> CloudProvider {
            CloudProvider(id: "/demo/\(name)", kind: kind, name: name, account: account, roots: [URL(fileURLWithPath: "/demo/\(name)")])
        }
        let rows: [(CloudProvider, Double, Double, Int, Int)] = [
            (provider(.iCloudDrive, "iCloud Drive", nil), 18.2, 46, 8_420, 12_310),
            (provider(.googleDrive, "Google Drive", "alex@example.com"), 6.4, 31, 2_105, 9_870),
            (provider(.oneDrive, "OneDrive", "Personal"), 2.1, 9.8, 640, 3_120),
            (provider(.dropbox, "Dropbox", nil), 0.9, 4.2, 310, 1_480),
        ]
        let folders = rows.map { row -> CloudFolderUsage in
            var usage = CloudFolderUsage(provider: row.0)
            usage.localBytes = gb(row.1)
            usage.cloudOnlyBytes = gb(row.2 - row.1)
            usage.localFiles = row.3
            usage.cloudOnlyFiles = row.4
            return usage
        }
        let files: [(String, Int, Double)] = [
            ("Thesis recordings.zip", 0, 5.6), ("Design archive 2024.zip", 1, 3.2),
            ("Photos export.zip", 0, 2.4), ("Team handbook videos.mov", 2, 1.1),
        ]
        let large = files.map { file in
            let p = rows[file.1].0
            return CloudLocalFile(url: p.roots[0].appendingPathComponent(file.0), providerID: p.id, providerName: p.name, sizeBytes: gb(file.2))
        }
        return CloudScan(folders: folders, largeLocal: large, optimizeStorage: true)
    }

    public func removeDownload(_ file: CloudLocalFile) throws {}
}
