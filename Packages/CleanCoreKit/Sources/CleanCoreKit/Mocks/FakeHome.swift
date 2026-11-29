import Foundation

/// Fixture generator: a fake home folder full of realistic junk, matching the sample data in
/// DESIGN_BRIEF.md. Used by tests, `cleanctl --demo` and the app's demo mode.
public enum FakeHome {
    public static func make(home: String = "/Users/alex", now: Date = Date()) -> InMemoryFileSystem {
        let fs = InMemoryFileSystem(home: home, freeSpace: 103_000_000_000)
        let day: TimeInterval = 86_400
        let mb: Int64 = 1_000_000

        func file(_ rel: String, _ size: Int64, ageDays: Double = 1) {
            fs.addFile(home + "/" + rel, size: size, modified: now.addingTimeInterval(-ageDays * day))
        }

        // User caches.
        file("Library/Caches/com.spotify.client/Storage/data.bin", 1_120 * mb)
        file("Library/Caches/Google/Chrome/Default/Cache/data_1", 640 * mb)
        file("Library/Caches/JetBrains/PyCharm2026.2/index.dat", 380 * mb, ageDays: 21)
        file("Library/Caches/com.apple.Safari/Cache.db", 120 * mb)        // excluded by rule
        file("Library/Caches/Homebrew/downloads/node--22.bottle.tar.gz", 860 * mb, ageDays: 6)

        // Logs.
        file("Library/Logs/DiagnosticReports/Docker-2026-11-21.ips", 96 * mb, ageDays: 12)
        file("Library/Logs/JetBrains/idea.log", 144 * mb, ageDays: 9)

        // Xcode.
        file("Library/Developer/Xcode/DerivedData/CleanAnalog-gfhdkqzbx/Build/data", 1_900 * mb)
        file("Library/Developer/Xcode/DerivedData/TelemetryKit-aqmvrlxe/Build/data", 1_200 * mb, ageDays: 4)
        file("Library/Developer/Xcode/DerivedData/Sandbox-cxhbtpewy/Build/data", 700 * mb, ageDays: 120)
        file("Library/Developer/Xcode/iOS DeviceSupport/iPhone16,1 18.2/Symbols/dyld", 3_400 * mb, ageDays: 60)

        // Developer caches.
        file(".npm/_cacache/content-v2/sha512/blob", 1_200 * mb)
        file(".cargo/registry/cache/index.crates.io/serde-1.0.crate", 210 * mb, ageDays: 30)

        // iOS backup.
        file("Library/Application Support/MobileSync/Backup/00008110-001A/Manifest.db", 38_600 * mb, ageDays: 107)

        // Trash.
        file(".Trash/old-installer.dmg", 2_300 * mb, ageDays: 3)

        // User content that must never be offered by junk rules.
        file("Documents/Diploma_draft_final_v7.docx", 54 * mb, ageDays: 40)
        file("Movies/Screen Recording 2026-03-11.mov", 4_200 * mb, ageDays: 260)
        fs.addDirectory(home + "/Library/Mail", readable: false)
        return fs
    }
}
