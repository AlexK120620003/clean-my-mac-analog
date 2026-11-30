import Foundation

/// Demo data mode: Chrome and Safari "installed", Chrome running with a few tabs. Nothing real is
/// read or sent; closing tabs only changes this in-memory list.
public final class DemoBrowserAutomation: BrowserAutomation, @unchecked Sendable {
    private let lock = NSLock()
    private var chromeTabs: [BrowserTab]

    public init() {
        let pages: [(String, String)] = [
            ("https://github.com/alexk/cleananalog/pulls", "Pull requests · cleananalog"),
            ("https://developer.apple.com/documentation/swiftui", "SwiftUI | Apple Developer Documentation"),
            ("https://developer.apple.com/documentation/swiftui", "SwiftUI | Apple Developer Documentation"),
            ("https://www.youtube.com/watch?v=demo", "WWDC session - YouTube"),
            ("https://mail.google.com/mail/u/0/#inbox", "Inbox (12)"),
            ("https://github.com/alexk/cleananalog/issues", "Issues · cleananalog"),
            ("https://news.ycombinator.com/", "Hacker News"),
            ("chrome://settings/", "Settings"),
        ]
        chromeTabs = pages.enumerated().map { i, page in
            BrowserTab(browserID: "chrome", windowID: i < 5 ? "1" : "2", tabID: "\(100 + i)", index: i < 5 ? i + 1 : i - 4,
                       title: page.1, url: page.0, isActive: i == 0 || i == 5)
        }
    }

    public func appPath(bundleID: String) -> String? {
        switch bundleID {
        case "com.google.Chrome": "/Applications/Google Chrome.app"
        case "com.apple.Safari": "/Applications/Safari.app"
        default: nil
        }
    }

    public func runningPIDs(bundleID: String) -> [Int32] { bundleID == "com.google.Chrome" ? [-1] : [] }

    public func access(bundleID: String, ask: Bool) -> AutomationAccess {
        bundleID == "com.google.Chrome" ? .allowed : .notRunning
    }

    public func tabs(_ browser: BrowserDefinition) throws -> [BrowserTab] {
        guard browser.id == "chrome" else { throw BrowserTabError.notRunning }
        return lock.withLock { chromeTabs }
    }

    public func close(_ tabs: [BrowserTab], in browser: BrowserDefinition) throws -> Int {
        let ids = Set(tabs.map(\.id))
        return lock.withLock {
            let before = chromeTabs.count
            chromeTabs.removeAll { ids.contains($0.id) }
            return before - chromeTabs.count
        }
    }

    public func reopen(_ urls: [String], in browser: BrowserDefinition) {
        lock.withLock {
            for url in urls {
                chromeTabs.append(BrowserTab(browserID: "chrome", windowID: "1", tabID: "\(200 + chromeTabs.count)",
                                             index: chromeTabs.count + 1, title: url, url: url))
            }
        }
    }

    public func openExtensionsPage(_ browser: BrowserDefinition) throws {}

    public func responsiblePID(_ pid: Int32) -> Int32? { nil }

    public func safariExtensions() -> [BrowserExtension] {
        [BrowserExtension(browserID: "safari", profile: "Safari", extensionID: "com.example.blocker", name: "Ads", version: "13.2",
                          kind: .addOn, isEnabled: nil, hasAllSitesAccess: false, url: nil, sizeBytes: 4_200_000, containingApp: "AdBlock Pro")]
    }
}
