import AppKit
import CleanCoreKit
import CoreServices
import Darwin
import Foundation

/// `BrowserAutomation` on Apple Events. Tabs are read and closed with JavaScript for Automation
/// through `/usr/bin/osascript` (macOS attributes the Automation permission to CleanAnalog, the
/// responsible process), so a slow or hung browser can only time out a child process.
public struct MacBrowserAutomation: BrowserAutomation {
    public init() {}

    public func appPath(bundleID: String) -> String? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.path
    }

    public func runningPIDs(bundleID: String) -> [Int32] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter { !$0.isTerminated }.map(\.processIdentifier)
    }

    public func access(bundleID: String, ask: Bool) -> AutomationAccess {
        guard !runningPIDs(bundleID: bundleID).isEmpty else { return .notRunning }
        var target = AEAddressDesc()
        let bytes = Array(bundleID.utf8)
        let created = bytes.withUnsafeBytes { AECreateDesc(DescType(typeApplicationBundleID), $0.baseAddress, $0.count, &target) }
        guard created == noErr else { return .notDetermined }
        defer { AEDisposeDesc(&target) }
        let status = AEDeterminePermissionToAutomateTarget(&target, AEEventClass(typeWildCard), AEEventID(typeWildCard), ask)
        switch status {
        case noErr: return .allowed
        case OSStatus(errAEEventNotPermitted): return .denied
        case OSStatus(procNotFound): return .notRunning
        default: return .notDetermined   // errAEEventWouldRequireUserConsent (-1744) and anything unexpected
        }
    }

    public func tabs(_ browser: BrowserDefinition) throws -> [BrowserTab] {
        guard let scripting = TabScripting.of(browser) else { throw BrowserTabError.unsupported }
        let result = ToolRunner.run("/usr/bin/osascript", ["-l", "JavaScript", "-e", BrowserTabScripts.read(scripting), browser.bundleID], timeout: 20)
        guard result.succeeded else { throw result.timedOut ? BrowserTabError.failed("\(browser.name) did not answer in time.") : BrowserTabError.from(scriptError: result.message) }
        return try BrowserTabScripts.parse(result.stdout, browserID: browser.id)
    }

    public func close(_ tabs: [BrowserTab], in browser: BrowserDefinition) throws -> Int {
        guard let scripting = TabScripting.of(browser) else { throw BrowserTabError.unsupported }
        guard !tabs.isEmpty else { return 0 }
        let result = ToolRunner.run("/usr/bin/osascript", ["-l", "JavaScript", "-e", BrowserTabScripts.close(scripting),
                                                           browser.bundleID, BrowserTabScripts.closeArgument(tabs)], timeout: 30)
        guard result.succeeded else { throw result.timedOut ? BrowserTabError.failed("\(browser.name) did not answer in time.") : BrowserTabError.from(scriptError: result.message) }
        let text = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if text == "NOT_RUNNING" { throw BrowserTabError.notRunning }
        return Int(text) ?? 0
    }

    public func reopen(_ urls: [String], in browser: BrowserDefinition) {
        let pages = urls.compactMap(URL.init(string:))
        guard !pages.isEmpty, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.bundleID) else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.open(pages, withApplicationAt: app, configuration: configuration, completionHandler: nil)
    }

    public func openExtensionsPage(_ browser: BrowserDefinition) throws {
        guard browser.engine == .chromium, TabScripting.of(browser) == .chromium else { throw BrowserTabError.unsupported }
        // Chromium refuses chrome:// links from other apps, but opens them in a tab made by its own scripting.
        let script = """
        function run(argv) {
          const app = Application(argv[0]);
          if (!app.running()) return "NOT_RUNNING";
          app.activate();
          if (app.windows.length === 0) { app.Window().make(); }
          const tab = app.Tab({ url: "chrome://extensions/" });
          app.windows[0].tabs.push(tab);
          return "OK";
        }
        """
        let result = ToolRunner.run("/usr/bin/osascript", ["-l", "JavaScript", "-e", script, browser.bundleID], timeout: 20)
        guard result.succeeded else { throw BrowserTabError.from(scriptError: result.message) }
        if result.stdout.contains("NOT_RUNNING") { throw BrowserTabError.notRunning }
    }

    public func responsiblePID(_ pid: Int32) -> Int32? {
        guard let lookup = Self.responsibilityLookup else { return nil }
        let responsible = lookup(pid)
        return responsible > 0 && responsible != pid ? responsible : nil
    }

    /// `responsibility_get_pid_responsible_for_pid` (libquarantine, part of libSystem). Activity
    /// Monitor uses it to put Safari's WebKit processes under Safari. Looked up at run time so a
    /// macOS without it only loses the Safari helper attribution.
    private static let responsibilityLookup: (@convention(c) (pid_t) -> pid_t)? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (pid_t) -> pid_t).self)
    }()

    public func safariExtensions() -> [BrowserExtension] {
        var all: [BrowserExtension] = []
        for point in SafariExtensionList.extensionPoints {
            let result = ToolRunner.run("/usr/bin/pluginkit", SafariExtensionList.arguments(for: point), timeout: 15)
            guard result.status == 0 else { continue }
            all += SafariExtensionList.parse(result.stdout)
        }
        var seen = Set<String>()
        return all.filter { seen.insert($0.extensionID).inserted }.map { ext in
            guard let url = ext.url else { return ext }
            return BrowserExtension(browserID: ext.browserID, profile: ext.profile, extensionID: ext.extensionID, name: ext.name,
                                    version: ext.version, kind: ext.kind, isEnabled: ext.isEnabled, hasAllSitesAccess: ext.hasAllSitesAccess,
                                    url: url, sizeBytes: Self.allocatedSize(url), containingApp: ext.containingApp)
        }
    }

    private static func allocatedSize(_ url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in walker {
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? 0)
        }
        return total
    }
}
