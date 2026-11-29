import Foundation

/// File kinds for the Large & Old Files filter (brief 5.5). Raw values are the `categoryID`.
public enum LargeFileKind: String, CaseIterable, Sendable, Codable {
    case video = "Video"
    case image = "Image"
    case archive = "Archive"
    case diskImage = "Disk image"
    case document = "Document"
    case other = "Other"

    static let byExtension: [String: LargeFileKind] = {
        var map: [String: LargeFileKind] = [:]
        for e in ["mov", "mp4", "m4v", "mkv", "avi", "wmv", "flv", "webm", "mpg", "mpeg", "3gp", "mts", "m2ts", "braw", "r3d", "prores"] { map[e] = .video }
        for e in PhotoKinds.extensions.union(["gif", "svg", "exr", "avif", "jxl", "ico", "icns"]) { map[e] = .image }
        for e in ["zip", "xip", "tar", "gz", "tgz", "bz2", "xz", "zst", "7z", "rar", "lz", "lzma", "cpgz", "pax", "jar", "whl"] { map[e] = .archive }
        for e in ["dmg", "iso", "img", "pkg", "mpkg", "sparseimage", "sparsebundle", "vmdk", "vdi", "qcow2", "vhd", "vhdx", "raw",
                  "pvm", "vmwarevm", "utm", "vbox", "ipsw"] { map[e] = .diskImage }
        for e in ["pdf", "doc", "docx", "xls", "xlsx", "xlsm", "ppt", "pptx", "key", "pages", "numbers", "pbix", "pbit", "psd", "ai",
                  "indd", "sketch", "fig", "txt", "rtf", "rtfd", "csv", "epub", "odt", "ods", "odp", "md"] { map[e] = .document }
        return map
    }()

    public static func classify(_ name: String) -> LargeFileKind {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return .other }
        return byExtension[name[name.index(after: dot)...].lowercased()] ?? .other
    }

    public var symbol: String {
        switch self {
        case .video: "film"
        case .image: "photo"
        case .archive: "doc.zipper"
        case .diskImage: "opticaldiscdrive"
        case .document: "doc.text"
        case .other: "doc"
        }
    }
}

/// Large & Old Files (brief 5.5): walks the home folder (without ~/Library and the Trash),
/// returns every file or bundle of at least `minimumSize`. Nothing is pre-selected: these are
/// the user's own files, so every item is `.review` and goes to the Trash only.
public struct LargeFilesScanner: Scanner {
    public let moduleID: ModuleID = .largeFiles
    public let services: DiskServices
    public let home: String
    public let minimumSize: Int64

    public init(services: DiskServices, home: String, minimumSize: Int64 = 50_000_000) {
        self.services = services
        self.home = DiskPath.normalize(home)
        self.minimumSize = minimumSize
    }

    /// Folders under home the scan never enters: app data is junk/uninstaller territory.
    /// Hidden folders (~/.npm, ~/.cargo...) are skipped too, see `skipHiddenDirectories`.
    public static func excludedFolders(home: String) -> [String] {
        ["Library", ".Trash"].map { DiskPath.join(home, $0) }
    }

    public func scan(options: ScanOptions) -> AsyncThrowingStream<ScanEvent, Error> {
        let home = self.home
        let minimum = self.minimumSize
        let lastUsed = services.lastUsed
        let walker = services.walker(root: home) { o in
            o.packagesAsFiles = true
            o.skipHiddenDirectories = true
            // The tree itself is not needed, only the onFile callback: keep it tiny.
            o.keepFilesAbove = .max
            o.excludedPaths += Self.excludedFolders(home: home) + options.exclusions.map { Self.expandTilde($0, home: home) }
        }
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let found = FoundFiles()
                    let summary = try await walker.walk(home, onFile: { file in
                        guard file.countedSize >= minimum else { return }
                        found.append(file)
                    }, onProgress: { p in
                        continuation.yield(.progress(ScanProgress(
                            moduleID: .largeFiles, currentPath: p.currentPath, itemsFound: found.count,
                            bytesFound: found.bytes, fraction: p.fraction
                        )))
                    })
                    let items = found.all
                        .filter { !Self.isInsidePackageOrBlocked($0.path) }
                        .map { Self.item(for: $0, lastUsed: lastUsed.lastUsedDate(for: $0.url), now: options.now) }
                        .sorted { $0.sizeBytes > $1.sizeBytes }
                    try Task.checkCancellation()
                    let result = ScanResult(
                        moduleID: .largeFiles,
                        startedAt: summary.startedAt,
                        finishedAt: Date(),
                        items: items,
                        inaccessible: summary.inaccessible.map { URL(fileURLWithPath: $0, isDirectory: true) }
                    )
                    continuation.yield(.finished(result))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Builds the review item. `lastUsed` comes from Spotlight; without it the modification date
    /// stands in, and the reason says so.
    static func item(for file: WalkedFile, lastUsed: Date?, now: Date) -> ScanItem {
        let kind = LargeFileKind.classify(file.entry.name)
        let reference = lastUsed ?? file.modified
        var reason: String
        if let reference {
            let months = Int(now.timeIntervalSince(reference) / (30 * 86_400))
            let when = months >= 12 ? "\(months / 12) year\(months >= 24 ? "s" : "")" : months >= 1 ? "\(months) month\(months > 1 ? "s" : "")" : nil
            if lastUsed != nil {
                reason = when.map { "Not opened for \($0)" } ?? "Opened recently"
            } else {
                reason = when.map { "Not modified for \($0) (no open date in Spotlight)" } ?? "Modified recently"
            }
        } else {
            reason = "Large file"
        }
        if file.isPackage { reason += ". Bundle, counted as one item" }
        return ScanItem(
            url: file.url,
            sizeBytes: file.countedSize,
            isDirectory: file.isPackage,
            moduleID: .largeFiles,
            categoryID: kind.rawValue,
            risk: .review,
            selectedByDefault: false,
            reason: reason,
            lastUsed: reference,
            requiresAdmin: false,
            mode: .trash
        )
    }

    /// Photos libraries are managed by Photos; never offer them or their contents.
    static func isInsidePackageOrBlocked(_ path: String) -> Bool {
        path.split(separator: "/").contains { $0.hasSuffix(".photoslibrary") }
    }

    static func expandTilde(_ path: String, home: String) -> String {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + path.dropFirst(1) }
        return path
    }
}

/// Thread-safe collector for the walker's onFile callback.
final class FoundFiles: @unchecked Sendable {
    private let lock = NSLock()
    private var files: [WalkedFile] = []
    private var total: Int64 = 0

    func append(_ file: WalkedFile) {
        lock.lock(); files.append(file); total += file.countedSize; lock.unlock()
    }

    var count: Int { lock.lock(); defer { lock.unlock() }; return files.count }
    var bytes: Int64 { lock.lock(); defer { lock.unlock() }; return total }
    var all: [WalkedFile] { lock.lock(); defer { lock.unlock() }; return files }
}

public extension SafetyPolicy {
    /// Policy for modules that remove the user's own files (Large Files, Space Map basket).
    /// Allowed: anything strictly inside a top-level folder of home, except ~/Library and the
    /// Trash, Trash mode only. System locations, Photos libraries and user exclusions stay blocked.
    static func userFiles(fileSystem: FileSystem, exclusions: [String]) -> SafetyPolicy {
        let home = fileSystem.homeDirectory.path
        let excluded = Set(LargeFilesScanner.excludedFolders(home: DiskPath.normalize(home)))
        let roots = ((try? fileSystem.contentsOfDirectory(at: fileSystem.homeDirectory)) ?? [])
            .filter { url in
                guard let info = try? fileSystem.info(at: url) else { return false }
                return info.isDirectory && !info.isSymlink && !excluded.contains(DiskPath.normalize(url.path))
            }
            .map(\.path)
        return SafetyPolicy(home: home, allowedRoots: roots, allowsUserContent: true, userExclusions: exclusions)
    }
}
