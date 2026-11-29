import Foundation

/// Demo stand-ins for the update services (Settings > Advanced > Demo data, tests,
/// `cleanctl --demo`). They match the apps from `AppDemo` and DESIGN_BRIEF.md 5.9.
/// Nothing here touches the network or runs a command.
public enum UpdatesDemo {
    public static let figmaFeed = URL(string: "https://updates.example.com/figma/appcast.xml")!

    public static let figmaAppcast = """
    <?xml version="1.0" encoding="utf-8"?>
    <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
      <channel>
        <title>Figma</title>
        <item>
          <title>Figma 127.0 beta</title>
          <sparkle:channel>beta</sparkle:channel>
          <sparkle:version>127.0.0</sparkle:version>
          <sparkle:shortVersionString>127.0</sparkle:shortVersionString>
          <enclosure url="https://updates.example.com/figma/127.0.zip" length="1" type="application/octet-stream"/>
        </item>
        <item>
          <title>Figma 126.2</title>
          <description><![CDATA[<h2>What's new</h2><ul><li>Variables in prototypes</li><li>Performance improvements</li></ul>]]></description>
          <sparkle:releaseNotesLink>https://updates.example.com/figma/126.2.html</sparkle:releaseNotesLink>
          <sparkle:minimumSystemVersion>13.0</sparkle:minimumSystemVersion>
          <enclosure url="https://updates.example.com/figma/126.2.zip" sparkle:version="126.2.0" sparkle:shortVersionString="126.2" length="1" type="application/octet-stream"/>
        </item>
        <item>
          <title>Figma 125.10</title>
          <enclosure url="https://updates.example.com/figma/125.10.zip" sparkle:version="125.10.0" sparkle:shortVersionString="125.10" length="1" type="application/octet-stream"/>
        </item>
      </channel>
    </rss>
    """

    public static let telegramLookup = """
    {"resultCount": 1, "results": [{"bundleId": "ru.keepcoder.Telegram", "version": "12.2", "trackId": 747648890,
      "trackViewUrl": "https://apps.apple.com/app/telegram/id747648890", "minimumOsVersion": "10.13",
      "releaseNotes": "Shared folders and minor fixes."}]}
    """

    public static let brewOutdated = """
    {"formulae": [], "casks": [{"name": "visual-studio-code", "installed_versions": ["1.106.0"], "current_version": "1.107.1"}]}
    """

    public static func checker(osVersion: String = "27.2") -> UpdateChecker {
        UpdateChecker(sparkle: DemoSparkleReader(), fetcher: DemoFeedFetcher(), homebrew: DemoHomebrewUpdates(), mas: nil,
                      osVersion: osVersion, country: "ie")
    }
}

public struct DemoSparkleReader: SparkleInfoReading {
    public init() {}

    public func sparkleInfo(for app: InstalledApp) -> SparkleAppInfo? {
        guard app.bundleID == "com.figma.Desktop" else { return nil }
        return SparkleAppInfo(feedURL: UpdatesDemo.figmaFeed, bundleVersion: "125.10.0", shortVersion: app.version)
    }
}

/// Serves the demo appcast and App Store lookup; everything else is "not found".
public struct DemoFeedFetcher: FeedFetching {
    public struct NotFound: Error {}
    public let responses: [String: Data]

    public init(responses: [String: Data]? = nil) {
        self.responses = responses ?? [
            UpdatesDemo.figmaFeed.absoluteString: Data(UpdatesDemo.figmaAppcast.utf8),
            "bundleId=ru.keepcoder.Telegram": Data(UpdatesDemo.telegramLookup.utf8),
        ]
    }

    public func fetch(_ url: URL) async throws -> Data {
        if let exact = responses[url.absoluteString] { return exact }
        if let partial = responses.first(where: { url.absoluteString.contains($0.key) }) { return partial.value }
        throw NotFound()
    }
}

public final class DemoHomebrewUpdates: HomebrewUpdateService, @unchecked Sendable {
    public let outdatedOutput: String
    private let lock = NSLock()
    private var upgradedTokens: [String] = []

    public init(outdatedOutput: String = UpdatesDemo.brewOutdated) {
        self.outdatedOutput = outdatedOutput
    }

    public var isAvailable: Bool { true }
    public var upgraded: [String] { lock.withLock { upgradedTokens } }

    public func refresh() async -> CommandResult { CommandResult(exitCode: 0, output: "Already up-to-date. (demo)") }

    public func outdatedCasks() async -> CommandResult { CommandResult(exitCode: 0, output: outdatedOutput) }

    public func upgrade(cask token: String) async -> CommandResult {
        lock.withLock { upgradedTokens.append(token) }
        return CommandResult(exitCode: 0, output: "==> Upgrading \(token) (demo, nothing installed)")
    }
}

public struct DemoMas: MasService {
    public let output: String
    public init(output: String) { self.output = output }
    public var isAvailable: Bool { true }
    public func outdated() async -> CommandResult { CommandResult(exitCode: 0, output: output) }
}

public struct DemoSystemUpdateStatus: SystemUpdateStatusReading {
    public init() {}
    public func status() -> SystemUpdateStatus {
        SystemUpdateStatus(currentVersion: "27.2", pending: [], lastCheck: Date().addingTimeInterval(-2 * 3_600))
    }
}

/// A fixed set of bundle IDs "installed elsewhere".
public struct DemoBundleLocator: BundleLocating {
    public let installed: Set<String>
    public init(installed: Set<String> = []) { self.installed = Set(installed.map { $0.lowercased() }) }
    public func isInstalled(bundleID: String) -> Bool { installed.contains(bundleID.lowercased()) }
}
