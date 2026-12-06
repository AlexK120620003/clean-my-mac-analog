import Foundation

/// Three months of made-up history for demo mode, screenshots and tests: an Xcode update,
/// Docker images, a Photos import, an iPhone backup and one cleanup, over slow cache growth.
/// Ends at `freeNow` free bytes at `now`.
public enum DiskHistoryDemo {
    struct Step {
        let daysAgo: Double
        let path: String
        let bytes: Int64
    }

    static let gb: Int64 = 1_000_000_000

    public static func samples(home: String = "/Users/alex", now: Date = Date(), total: Int64 = 494_000_000_000,
                               freeNow: Int64 = 103_000_000_000, days: Int = 91) -> [DiskSample] {
        let h = home
        let docker = h + "/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw"
        let leaves: [String: Int64] = [
            docker: 12 * gb + 800_000_000,
            h + "/Library/Developer/CoreSimulator/Volumes": 9 * gb,
            h + "/Library/Developer/Xcode/DerivedData": 6 * gb,
            h + "/Library/Developer/Xcode/iOS DeviceSupport": 4 * gb,
            h + "/Library/Application Support/MobileSync/Backup": 0,
            h + "/Library/Caches/com.apple.Safari": 900_000_000,
            h + "/Library/Caches/com.spotify.client": 1_400_000_000,
            h + "/Library/Caches/Google": 1_100_000_000,
            h + "/Library/Mail": 3 * gb,
            h + "/Downloads": 8 * gb,
            h + "/Pictures/Photos Library.photoslibrary": 31 * gb,
            h + "/Documents": 46 * gb,
            h + "/Desktop": 2 * gb,
            "/Applications/Xcode.app": 11 * gb,
            "/Applications/Other apps": 27 * gb,
            "/Library/Application Support": 6 * gb,
        ]
        let steps: [Step] = [
            Step(daysAgo: 79, path: h + "/Library/Caches/com.apple.Safari", bytes: 1_100_000_000),
            Step(daysAgo: 58, path: h + "/Pictures/Photos Library.photoslibrary", bytes: 9_200_000_000),
            Step(daysAgo: 45, path: docker, bytes: 5_400_000_000),
            Step(daysAgo: 24.3, path: h + "/Library/Developer/CoreSimulator/Volumes", bytes: 5_200_000_000),
            Step(daysAgo: 24.3, path: "/Applications/Xcode.app", bytes: 2_100_000_000),
            Step(daysAgo: 24.2, path: h + "/Library/Developer/Xcode/DerivedData", bytes: 600_000_000),
            Step(daysAgo: 15.4, path: docker, bytes: 6_000_000_000),
            Step(daysAgo: 15.4, path: h + "/Library/Caches/Google", bytes: 300_000_000),
            Step(daysAgo: 8.5, path: h + "/Library/Caches/com.spotify.client", bytes: -1_300_000_000),
            Step(daysAgo: 8.5, path: h + "/Library/Caches/com.apple.Safari", bytes: -900_000_000),
            Step(daysAgo: 8.5, path: h + "/Library/Developer/Xcode/DerivedData", bytes: -400_000_000),
            Step(daysAgo: 4.6, path: h + "/Library/Application Support/MobileSync/Backup", bytes: 3_400_000_000),
            Step(daysAgo: 4.6, path: h + "/Downloads", bytes: 700_000_000),
        ]
        // Slow growth per day.
        let drift: [String: Int64] = [
            h + "/Library/Caches/com.spotify.client": 35_000_000,
            h + "/Library/Caches/Google": 25_000_000,
            h + "/Library/Mail": 12_000_000,
            h + "/Downloads": 20_000_000,
        ]
        // Not in any folder: a macOS update 79 days ago, then a slow creep (snapshots, system).
        func unexplained(_ age: Double) -> Int64 {
            (age <= 79 ? 5 * gb : 0) + Int64((Double(days) - age) * 30_000_000)
        }
        func leafSizes(_ age: Double) -> [String: Int64] {
            var out = leaves
            for s in steps where s.daysAgo >= age { out[s.path, default: 0] += s.bytes }
            for (p, perDay) in drift { out[p, default: 0] += Int64(Double(perDay) * (Double(days) - age)) }
            return out
        }
        func usedByFolders(_ age: Double) -> Int64 { leafSizes(age).values.reduce(0, +) }
        let base = freeNow + usedByFolders(0) + unexplained(0)
        func free(_ age: Double) -> Int64 { base - usedByFolders(age) - unexplained(age) }

        let roots = [h, "/Applications", "/Library"]
        func folders(_ age: Double) -> [String: Int64] {
            var out: [String: Int64] = [:]
            for (leaf, size) in leafSizes(age) {
                var p = leaf
                while true {
                    out[p, default: 0] += size
                    if roots.contains(p) { break }
                    let parent = (p as NSString).deletingLastPathComponent
                    if parent == p || parent == "/" { break }
                    p = parent
                }
            }
            return out.filter { $0.value >= FolderSizes.minBytes }
        }

        var out: [DiskSample] = []
        var age = Double(days)
        while age >= 0 {
            let date = now.addingTimeInterval(-age * 86_400)
            // Folder check once a day around 03:00 (age fraction .875 ≈ 21 hours before "now" boundary).
            let isFolderCheck = abs(age - age.rounded(.down) - 0.5) < 0.01
            out.append(DiskSample(date: date, free: free(age), purgeable: 7_000_000_000, total: total,
                                  folders: isFolderCheck ? folders(age) : nil, roots: isFolderCheck ? roots : nil,
                                  source: isFolderCheck ? "walk" : nil))
            age -= 0.25
        }
        // The latest folder check: an hour ago.
        out.append(DiskSample(date: now.addingTimeInterval(-3600), free: free(0.04), purgeable: 7_000_000_000, total: total,
                              folders: folders(0.04), roots: roots, source: "walk"))
        return out.sorted { $0.date < $1.date }
    }
}
