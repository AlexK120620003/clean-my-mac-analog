import Foundation

// WP8: recent items in the Apple menu and Finder. macOS keeps them as `.sfl3` (older: `.sfl2`)
// files in ~/Library/Application Support/com.apple.sharedfilelist. The format is undocumented,
// so we only count entries and move whole lists to the Trash (PLAN.md 2.8).

public struct RecentItemsList: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable {
        case applications, documents, servers, hosts
        /// Documents one app opened (Dock and File > Open Recent). `bundleID` is set.
        case appDocuments
    }

    public let url: URL
    public let kind: Kind
    public let bundleID: String?
    public let sizeBytes: Int64
    public let count: Int?

    public var id: String { url.path }

    public var title: String {
        switch kind {
        case .applications: "Recent apps"
        case .documents: "Recent documents"
        case .servers: "Recent servers"
        case .hosts: "Recent hosts"
        case .appDocuments: bundleID ?? url.lastPathComponent
        }
    }
}

public struct RecentItemsSummary: Sendable {
    public let lists: [RecentItemsList]
    /// False when macOS refuses to list the folder (Full Disk Access is off).
    public let isAccessible: Bool

    public init(lists: [RecentItemsList], isAccessible: Bool = true) {
        self.lists = lists
        self.isAccessible = isAccessible
    }

    public var totalCount: Int? {
        let counts = lists.compactMap(\.count)
        return counts.isEmpty ? nil : counts.reduce(0, +)
    }

    public var appListCount: Int { lists.filter { $0.kind == .appDocuments }.count }
    public var isEmpty: Bool { lists.isEmpty }

    /// Files to move to the Trash when the user clears recent items.
    public var scanItems: [ScanItem] {
        lists.map { list in
            ScanItem(url: list.url, sizeBytes: list.sizeBytes, isDirectory: false, moduleID: .privacy,
                     categoryID: "recent-items", risk: .review, reason: list.title, mode: .trash)
        }
    }

    public func policy(home: String, exclusions: [String]) -> SafetyPolicy {
        SafetyPolicy(home: home, allowedRoots: [], allowedExactPaths: lists.map(\.url.path), userExclusions: exclusions)
    }
}

public struct RecentItemsLocator: Sendable {
    public static let folder = "~/Library/Application Support/com.apple.sharedfilelist"
    static let appFolder = "com.apple.LSSharedFileList.ApplicationRecentDocuments"
    static let globalLists: [(String, RecentItemsList.Kind)] = [
        ("RecentApplications", .applications), ("RecentDocuments", .documents),
        ("RecentServers", .servers), ("RecentHosts", .hosts),
    ]
    /// `sharedfilelistd` keeps the lists in memory; restarting it after the files move makes
    /// it start empty instead of writing the old lists back.
    public static let restartDaemon = (executable: "/usr/bin/killall", arguments: ["sharedfilelistd"])

    public let fileSystem: FileSystem
    public let reader: PrivacyDataReader

    public init(fileSystem: FileSystem, reader: PrivacyDataReader) {
        self.fileSystem = fileSystem
        self.reader = reader
    }

    public func scan() -> RecentItemsSummary {
        let root = URL(fileURLWithPath: fileSystem.expandTilde(Self.folder))
        if fileSystem.exists(root), (try? fileSystem.contentsOfDirectory(at: root)) == nil {
            return RecentItemsSummary(lists: [], isAccessible: false)
        }
        var lists: [RecentItemsList] = []
        for (name, kind) in Self.globalLists {
            for ext in ["sfl3", "sfl2"] {
                let url = root.appendingPathComponent("com.apple.LSSharedFileList.\(name).\(ext)")
                if let list = list(url, kind: kind, bundleID: nil) { lists.append(list) }
            }
        }
        let appRoot = root.appendingPathComponent(Self.appFolder)
        let appFiles = ((try? fileSystem.contentsOfDirectory(at: appRoot)) ?? [])
            .filter { ["sfl3", "sfl2"].contains($0.pathExtension) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for url in appFiles {
            let bundleID = url.deletingPathExtension().lastPathComponent
            if let list = list(url, kind: .appDocuments, bundleID: bundleID) { lists.append(list) }
        }
        return RecentItemsSummary(lists: lists)
    }

    private func list(_ url: URL, kind: RecentItemsList.Kind, bundleID: String?) -> RecentItemsList? {
        guard let info = try? fileSystem.info(at: url), !info.isDirectory, !info.isSymlink else { return nil }
        return RecentItemsList(url: url, kind: kind, bundleID: bundleID, sizeBytes: info.allocatedSize,
                               count: reader.count(.sharedFileList(file: url)))
    }
}
