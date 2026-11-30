import CleanCoreKit
import Darwin
import Foundation

/// Finds the current user's Trash folder on every mounted drive other than the startup disk:
/// `/Volumes/<drive>/.Trashes/<uid>`. Finder creates it the first time you trash something there.
public enum MacVolumeTrashes {
    public static func current(volumesRoot: String = "/Volumes") -> [String] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: volumesRoot) else { return [] }
        let uid = getuid()
        return names.sorted().compactMap { name in
            let drive = volumesRoot + "/" + name
            // "/Volumes/Macintosh HD" is a symlink to "/": the startup disk uses ~/.Trash instead.
            guard let type = try? fm.attributesOfItem(atPath: drive)[.type] as? FileAttributeType,
                  type == .typeDirectory else { return nil }
            let trash = drive + "/.Trashes/\(uid)"
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: trash, isDirectory: &isDir), isDir.boolValue else { return nil }
            return trash
        }
    }
}
