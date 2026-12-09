import Foundation

/// Extra System Junk fixtures on top of `FakeHome.make()`: one item for most WP1 rules,
/// plus a few traps that must never be offered. Kept separate from the shared fixture so
/// other work packages can extend `FakeHome` without conflicts.
public extension FakeHome {
    /// `$TMPDIR` inside the fake file system.
    static let demoTempDirectory = "/private/var/folders/zz/zyxvpxvq6csfxvn_n0000000000000/T"

    /// Variables for resolving junk rules against the fake home.
    static var junkVariables: [String: String] { ["TMPDIR": demoTempDirectory] }

    /// Backup folder of the demo iPhone (from `FakeHome.make()`).
    static func demoBackupFolder(home: String = "/Users/alex") -> String {
        home + "/Library/Application Support/MobileSync/Backup/00008110-001A"
    }

    /// Folder of the demo simulator (added by `addJunkExtras`).
    static func demoSimulatorFolder(home: String = "/Users/alex") -> String {
        home + "/Library/Developer/CoreSimulator/Devices/5E2A7C1B-9D40-4F6E-8A13-0C2B7D9E4F51"
    }

    static func demoJunkDetails(home: String = "/Users/alex") -> StaticJunkDetails {
        StaticJunkDetails(
            backups: [
                demoBackupFolder(home: home): IOSBackupInfo(deviceName: "Alex's iPhone", productType: "iPhone16,1", productVersion: "18.2"),
            ],
            simulators: [
                demoSimulatorFolder(home: home): SimulatorDeviceInfo(name: "iPhone 16 Pro", runtime: "com.apple.CoreSimulator.SimRuntime.iOS-18-2"),
            ]
        )
    }

    /// The fake home with the junk extras added.
    static func makeWithJunk(home: String = "/Users/alex", now: Date = Date()) -> InMemoryFileSystem {
        let fs = make(home: home, now: now)
        addJunkExtras(to: fs, home: home, now: now)
        return fs
    }

    static func addJunkExtras(to fs: InMemoryFileSystem, home: String = "/Users/alex", now: Date = Date()) {
        let day: TimeInterval = 86_400
        let mb: Int64 = 1_000_000

        func file(_ path: String, _ size: Int64, ageDays: Double = 1) {
            let absolute = path.hasPrefix("/") ? path : home + "/" + path
            fs.addFile(absolute, size: size, modified: now.addingTimeInterval(-ageDays * day))
        }

        // Temporary files: only the old one qualifies.
        // Files directly in $TMPDIR: a folder's own date changes whenever its contents do.
        file(demoTempDirectory + "/node-compile-cache-v22.bin", 180 * mb, ageDays: 9)
        file(demoTempDirectory + "/fresh-download.part", 400 * mb, ageDays: 0)
        file(demoTempDirectory + "/com.apple.dt.Xcode.pbxbuild/x", 50 * mb, ageDays: 30)

        // Crash reports (a second one next to the shared fixture).
        file("Library/Logs/DiagnosticReports/Xcode-2026-11-02.ips", 4 * mb, ageDays: 27)

        // Xcode extras.
        file("Library/Developer/CoreSimulator/Caches/dyld/24C101/dyld_sim_shared_cache_arm64e", 2_100 * mb, ageDays: 14)
        file("Library/Developer/Xcode/UserData/Previews/Simulator Devices/6A1F/data/x", 900 * mb, ageDays: 5)
        file("Library/Developer/Xcode/Archives/2026-10-14/CleanAnalog 0.1.xcarchive/Info.plist", 310 * mb, ageDays: 46)
        // A simulator with an app installed, next to CoreSimulator's own index of the folder.
        file(demoSimulatorFolder(home: home) + "/data/Containers/Data/Application/x", 3_730 * mb, ageDays: 21)
        file("Library/Developer/CoreSimulator/Devices/device_set.plist", 23_417, ageDays: 21)

        // Developer caches that live inside ~/Library/Caches must not show up as user caches too.
        file("Library/Caches/Yarn/v6/npm-react-19.0.0/package.tgz", 520 * mb, ageDays: 2)
        file("Library/Caches/CocoaPods/Pods/Release/Alamofire/x", 140 * mb, ageDays: 33)
        file("Library/Caches/org.swift.swiftpm/repositories/swift-collections/x", 260 * mb, ageDays: 3)
        file(".gradle/caches/modules-2/files-2.1/x.jar", 1_400 * mb, ageDays: 18)
        file(".bun/install/cache/react@19.0.0/x", 90 * mb, ageDays: 6)

        // A cache of an app that is "running" in tests (ScanOptions.runningBundleIDs).
        file("Library/Caches/com.example.running/data", 75 * mb)

        // Device firmware.
        file("Library/iTunes/iPhone Software Updates/iPhone16,1_18.2_22C152_Restore.ipsw", 8_300 * mb, ageDays: 70)

        // System-wide (needs admin).
        file("/Library/Caches/com.vendor.updater/payload.pkg", 640 * mb, ageDays: 40)
        file("/Library/Caches/com.apple.iconservices.store/x", 300 * mb, ageDays: 2)
        file("/private/var/log/system.log.3.gz", 12 * mb, ageDays: 20)
        file("/private/var/log/system.log", 8 * mb, ageDays: 0)
    }
}
