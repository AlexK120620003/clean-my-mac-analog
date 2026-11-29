import CleanCoreKit
import Foundation

/// WP2 helpers on top of the service registry. Space Map and Large Files remove the user's own
/// files, so they use a dedicated policy (Trash only, inside home's top-level folders, never
/// ~/Library) instead of the rule-based one.
extension AppEnvironment {
    func userFilesPolicy(exclusions: [String]) -> SafetyPolicy {
        .userFiles(fileSystem: fileSystem, exclusions: exclusions)
    }

    func userFilesRemover(exclusions: [String]) -> SafeRemover {
        SafeRemover(fileSystem: fileSystem, operations: operations, policy: userFilesPolicy(exclusions: exclusions), log: log)
    }
}
