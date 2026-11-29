import Foundation

/// Duplicate fixtures for demo mode and tests, matching the Duplicates sample in the brief.
/// Kept in its own file so `FakeHome.make()` stays shared and conflict-free.
public extension FakeHome {
    /// Adds duplicate files to `fs` and returns a content reader that knows which ones match.
    /// `differsInMiddle` marks a file whose bytes differ from its twin in the middle only.
    @discardableResult
    static func addDuplicates(to fs: InMemoryFileSystem, home: String = "/Users/alex", now: Date = Date()) -> InMemoryContentReader {
        let reader = InMemoryContentReader(fallback: fs)
        let mb: Int64 = 1_000_000
        func file(_ rel: String, _ size: Int64, key: String, ageDays: Double, differsInMiddle: Bool = false) {
            let path = home + "/" + rel
            let modified = now.addingTimeInterval(-ageDays * 86_400)
            fs.addFile(path, size: size, modified: modified)
            // Contents are synthesised byte by byte, so the demo reader reports a thousandth of
            // the size: hashing stays instant while every stage still runs.
            let logical = size / 1000
            reader.set(path, .init(size: logical, key: key, modified: modified, flippedByte: differsInMiddle ? logical / 2 : nil))
        }

        file("Pictures/Export/IMG_4120.HEIC", 4 * mb, key: "img4120", ageDays: 90)
        file("Downloads/IMG_4120.HEIC", 4 * mb, key: "img4120", ageDays: 88)
        file("Desktop/To sort/IMG_4120 copy.HEIC", 4 * mb, key: "img4120", ageDays: 30)

        file("Downloads/ubuntu-24.04-desktop-arm64.iso", 775 * mb, key: "ubuntu", ageDays: 190)
        file("Developer/vm-images/ubuntu-24.04-desktop-arm64.iso", 775 * mb, key: "ubuntu", ageDays: 185)

        file("Documents/Diploma/Diploma_draft_final_v7.docx", 54 * mb, key: "diploma7", ageDays: 40)
        file("Desktop/Diploma_draft_final_v7.docx", 54 * mb, key: "diploma7", ageDays: 41)
        file("Downloads/Diploma_draft_final_v7 (1).docx", 54 * mb, key: "diploma7", ageDays: 41)

        file("Downloads/brand-assets.zip", 420 * mb, key: "brand", ageDays: 200)
        file("Documents/Archive/brand-assets.zip", 420 * mb, key: "brand", ageDays: 199)

        file("Downloads/invoice-2026-10.pdf", 2 * mb, key: "invoice", ageDays: 50)
        file("Documents/Finance/invoice-2026-10.pdf", 2 * mb, key: "invoice", ageDays: 49)

        // A code project: its copy is kept, the loose one in Downloads is offered.
        file("Developer/site/assets/hero.png", 3 * mb, key: "hero", ageDays: 70)
        file("Downloads/hero.png", 3 * mb, key: "hero", ageDays: 72)
        fs.addDirectory(home + "/Developer/site/.git")

        // Traps: same size, different bytes (in the middle), so not duplicates.
        file("Movies/take1.mov", 300 * mb, key: "take", ageDays: 10)
        file("Movies/take2.mov", 300 * mb, key: "take", ageDays: 10, differsInMiddle: true)
        return reader
    }
}
