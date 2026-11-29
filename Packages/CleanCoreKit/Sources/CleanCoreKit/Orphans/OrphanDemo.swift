import Foundation

/// Extra leftovers of removed apps for the fake home folder, on top of the Zoom ones in
/// `AppDemo`. Matches the Leftovers sample data from DESIGN_BRIEF.md 5.10.
public enum OrphanDemo {
    public static let brokenAgentPath = "~/Library/LaunchAgents/com.example.updater.plist"
    public static let homebrewAgentPath = "~/Library/LaunchAgents/homebrew.mxcl.postgresql@16.plist"

    public static func install(into fs: InMemoryFileSystem, now: Date = Date()) {
        let home = fs.homeDirectory.path
        let day: TimeInterval = 86_400
        let mb: Int64 = 1_000_000
        func file(_ path: String, _ size: Int64, ageDays: Double) {
            let full = path.hasPrefix("~/") ? home + path.dropFirst(1) : path
            fs.addFile(full, size: size, modified: now.addingTimeInterval(-ageDays * day))
        }
        // Discord, removed half a year ago: a plain folder plus its bundle ID in three places.
        file("~/Library/Application Support/discord/Cache/data_1", 260 * mb, ageDays: 190)
        file("~/Library/Caches/com.hnc.Discord/Cache.db", 90 * mb, ageDays: 190)
        file("~/Library/Preferences/com.hnc.Discord.plist", 12_000, ageDays: 190)
        file("~/Library/Saved Application State/com.hnc.Discord.savedState/windows.plist", 40_000, ageDays: 190)
        // Sketch: one trace only, so low confidence.
        file("~/Library/Application Support/com.bohemiancoding.sketch3/Plugins/data", 120 * mb, ageDays: 400)
        // An updater agent whose program is gone, and a Homebrew service that still works.
        file(brokenAgentPath, 2_000, ageDays: 500)
        file(homebrewAgentPath, 2_000, ageDays: 30)
        file("/opt/homebrew/opt/postgresql@16/bin/postgres", 10 * mb, ageDays: 30)
    }

    /// Launch agent plists for the demo agents, keyed by full path.
    public static func readData(home: String) -> @Sendable (URL) -> Data? {
        let agents: [String: [String: Any]] = [
            home + brokenAgentPath.dropFirst(1): [
                "Label": "com.example.updater",
                "ProgramArguments": [home + "/Library/Application Support/ExampleUpdater/updater", "--check"],
                "StartInterval": 3_600,
            ],
            home + homebrewAgentPath.dropFirst(1): [
                "Label": "homebrew.mxcl.postgresql@16",
                "ProgramArguments": ["/opt/homebrew/opt/postgresql@16/bin/postgres", "-D", "/opt/homebrew/var/postgresql@16"],
                "RunAtLoad": true,
            ],
        ]
        var data: [String: Data] = [:]
        for (path, plist) in agents {
            data[path] = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        }
        let frozen = data
        return { url in frozen[url.path] }
    }
}
