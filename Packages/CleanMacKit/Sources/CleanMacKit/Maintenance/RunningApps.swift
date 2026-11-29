import AppKit
import Foundation

/// Running-app checks for tasks that need an app closed first (Speed up Mail).
public enum RunningApps {
    public static func isRunning(bundleID: String) async -> Bool {
        await MainActor.run {
            NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == bundleID }
        }
    }
}
