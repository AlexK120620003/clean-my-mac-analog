import CleanMacKit
import Foundation

/// Entry point. `CleanAnalog --scheduled-cleanup` (started hourly by the WP11 launchd agent)
/// runs headless and exits without creating any window; anything else starts the SwiftUI app.
@main
enum Main {
    @MainActor
    static func main() {
        if CommandLine.arguments.contains(BackgroundServices.cleanupArgument) {
            Task { @MainActor in exit(await ScheduledCleanup.run()) }
            // Parks the main thread and keeps serving the main queue, so the task above can run.
            dispatchMain()
        }
        CleanAnalogApp.main()
    }
}
