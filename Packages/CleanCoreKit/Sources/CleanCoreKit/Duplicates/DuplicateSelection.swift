import Foundation

/// Which copy of a duplicate group to keep (brief 5.6, "Auto-select rules").
public enum KeepRule: Hashable, Sendable, Codable {
    /// Keeps the copy that looks like the original: not in Downloads, not named "copy" or "(1)",
    /// then the oldest, then the shortest path.
    case smart
    case newest
    case oldest
    /// Keeps a copy inside this folder when there is one, otherwise falls back to `smart`.
    case inFolder(String)

    public var title: String {
        switch self {
        case .smart: "Keep the original"
        case .newest: "Keep newest"
        case .oldest: "Keep oldest"
        case let .inFolder(path): "Keep in \((path as NSString).lastPathComponent)"
        }
    }
}

public enum DuplicateSelection {
    /// Index of the copy to keep. Copies inside code projects are preferred as keepers:
    /// removing one of those can break a build, removing the loose copy cannot.
    public static func keeperIndex(in group: DuplicateGroup, rule: KeepRule, home: String) -> Int {
        let files = group.files
        guard files.count > 1 else { return 0 }
        let smartOrder = files.indices.sorted { smartLess(files[$0], files[$1], home: home) }
        let candidates: [Int]
        let inProject = files.indices.filter { files[$0].inCodeProject }
        candidates = inProject.isEmpty ? Array(files.indices) : inProject

        func rank(_ i: Int) -> Int { smartOrder.firstIndex(of: i) ?? i }
        switch rule {
        case .smart:
            return candidates.min { rank($0) < rank($1) } ?? 0
        case .newest:
            return candidates.min { a, b in
                let da = files[a].modified ?? .distantPast, db = files[b].modified ?? .distantPast
                return da != db ? da > db : rank(a) < rank(b)
            } ?? 0
        case .oldest:
            return candidates.min { a, b in
                let da = files[a].modified ?? .distantFuture, db = files[b].modified ?? .distantFuture
                return da != db ? da < db : rank(a) < rank(b)
            } ?? 0
        case let .inFolder(folder):
            let root = DiskPath.normalize(folder)
            let inside = candidates.filter { DiskPath.isInside(files[$0].path, root) }
            return (inside.isEmpty ? candidates : inside).min { rank($0) < rank($1) } ?? 0
        }
    }

    /// Paths to pre-select: every copy except the keeper, minus copies in code projects and
    /// copies the removal policy refuses. Never returns every copy of a group.
    public static func autoSelect(
        _ groups: [DuplicateGroup],
        rule: KeepRule,
        home: String,
        isRemovable: (DuplicateFile) -> Bool
    ) -> Set<String> {
        var selected = Set<String>()
        for group in groups {
            let keeper = keeperIndex(in: group, rule: rule, home: home)
            for (i, file) in group.files.enumerated() where i != keeper && !file.inCodeProject && isRemovable(file) {
                selected.insert(file.path)
            }
        }
        return selected
    }

    // MARK: Smart ordering

    /// True when `a` is a better keeper than `b`.
    static func smartLess(_ a: DuplicateFile, _ b: DuplicateFile, home: String) -> Bool {
        let pa = penalty(a, home: home), pb = penalty(b, home: home)
        if pa != pb { return pa < pb }
        let ma = a.modified ?? .distantFuture, mb = b.modified ?? .distantFuture
        if ma != mb { return ma < mb }
        let da = a.path.split(separator: "/").count, db = b.path.split(separator: "/").count
        if da != db { return da < db }
        return a.path < b.path
    }

    /// Higher means "looks more like a stray copy".
    static func penalty(_ file: DuplicateFile, home: String) -> Int {
        var score = 0
        let home = DiskPath.normalize(home)
        if DiskPath.isInside(file.path, home + "/Downloads") { score += 3 }
        if DiskPath.isInside(file.path, home + "/Desktop") { score += 1 }
        let components = file.folder.split(separator: "/").map { $0.lowercased() }
        if components.contains(where: { ["tmp", "temp", "backup", "backups", "old", "copies"].contains($0) }) { score += 1 }
        if looksLikeCopy(file.name) { score += 2 }
        return score
    }

    /// "report copy.pdf", "report copy 2.pdf", "report (1).pdf", "Copy of report.pdf".
    public static func looksLikeCopy(_ name: String) -> Bool {
        let stem: Substring
        if let dot = name.lastIndex(of: "."), dot != name.startIndex {
            stem = name[..<dot]
        } else {
            stem = Substring(name)
        }
        let lower = stem.lowercased()
        if lower.hasPrefix("copy of ") { return true }
        if lower.hasSuffix(" copy") { return true }
        if let range = lower.range(of: " copy ", options: .backwards),
           lower[range.upperBound...].allSatisfy(\.isNumber), range.upperBound < lower.endIndex { return true }
        // " (1)" with a short number at the end.
        if lower.hasSuffix(")"), let open = lower.lastIndex(of: "("), open > lower.startIndex,
           lower[lower.index(before: open)] == " " {
            let digits = lower[lower.index(after: open)..<lower.index(before: lower.endIndex)]
            if !digits.isEmpty, digits.count <= 3, digits.allSatisfy(\.isNumber) { return true }
        }
        return false
    }
}

// MARK: - Removal plan

/// What the Duplicates screen hands to `SafeRemover`, after checking every group again:
/// at least one unselected copy must still exist unchanged, and a selected copy is only
/// removed if it is unchanged since it was hashed (same size and modification date).
public struct DuplicateRemovalPlan: Sendable {
    public struct Skip: Sendable, Hashable {
        public let path: String
        public let reason: String
    }

    public let items: [ScanItem]
    public let skipped: [Skip]

    public var bytes: Int64 { items.reduce(0) { $0 + $1.sizeBytes } }

    public static func make(
        groups: [DuplicateGroup],
        selection: Set<String>,
        reader: FileContentReader,
        home: String
    ) -> DuplicateRemovalPlan {
        var items: [ScanItem] = []
        var skipped: [Skip] = []
        for group in groups {
            let chosen = group.files.filter { selection.contains($0.path) }
            guard !chosen.isEmpty else { continue }
            let kept = group.files.filter { !selection.contains($0.path) }
            guard let keeper = kept.first(where: { isUnchanged($0, reader: reader) }) else {
                let reason = kept.isEmpty ? "Every copy was selected; one copy is always kept"
                                          : "The copy you keep changed or is gone; rescan first"
                skipped += chosen.map { Skip(path: $0.path, reason: reason) }
                continue
            }
            for file in chosen {
                guard isUnchanged(file, reader: reader) else {
                    skipped.append(Skip(path: file.path, reason: "Changed since the scan"))
                    continue
                }
                items.append(ScanItem(
                    url: file.url,
                    sizeBytes: file.allocatedSize,
                    isDirectory: false,
                    moduleID: .duplicates,
                    categoryID: "duplicate",
                    risk: .review,
                    selectedByDefault: false,
                    reason: "Identical to \(PathFormat.abbreviated(keeper.path, home: home))",
                    lastUsed: file.modified,
                    requiresAdmin: false,
                    mode: .trash
                ))
            }
        }
        return DuplicateRemovalPlan(items: items, skipped: skipped)
    }

    static func isUnchanged(_ file: DuplicateFile, reader: FileContentReader) -> Bool {
        guard let handle = try? reader.open(file.path) else { return false }
        defer { handle.close() }
        guard handle.size == file.logicalSize else { return false }
        if let then = file.modified, let now = handle.modified {
            return abs(then.timeIntervalSince(now)) < 0.001
        }
        return true
    }
}
