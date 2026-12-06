import Foundation

// Browser Care: open tabs read through Apple Events (Automation permission), and the scripts
// that read and close them. Pure data and parsing; CleanMacKit runs the scripts.

/// One open tab, as the browser reported it.
public struct BrowserTab: Sendable, Hashable, Identifiable {
    public let browserID: String
    /// Window id as the browser's scripting dictionary reports it.
    public let windowID: String
    /// Chromium tab id. Safari tabs have no id, so the 1-based index is used instead.
    public let tabID: String
    /// 1-based position in its window.
    public let index: Int
    public let title: String
    public let url: String
    public let isActive: Bool

    public init(browserID: String, windowID: String, tabID: String, index: Int, title: String, url: String, isActive: Bool = false) {
        self.browserID = browserID
        self.windowID = windowID
        self.tabID = tabID
        self.index = index
        self.title = title
        self.url = url
        self.isActive = isActive
    }

    public var id: String { "\(browserID)/\(windowID)/\(tabID)" }

    /// "github.com" for "https://www.github.com/x". Internal pages ("chrome://settings") keep their scheme.
    public var host: String {
        guard let components = URLComponents(string: url), let scheme = components.scheme?.lowercased() else { return url }
        let host = components.host ?? ""
        if scheme == "http" || scheme == "https" {
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        return host.isEmpty ? "\(scheme):" : "\(scheme)://\(host)"
    }

    /// URL without the fragment, for duplicate detection ("#section" links to the same page).
    public var pageKey: String {
        guard var components = URLComponents(string: url) else { return url }
        components.fragment = nil
        return components.string ?? url
    }

    /// Pages the browser itself shows (new tab, settings). Reopening them by URL is not always possible.
    public var isInternal: Bool {
        guard let scheme = URLComponents(string: url)?.scheme?.lowercased() else { return true }
        return !["http", "https", "file"].contains(scheme)
    }
}

/// How a browser can be asked about its tabs.
public enum TabScripting: String, Sendable {
    /// Chrome, Brave, Edge, Vivaldi, Chromium: the Chromium scripting dictionary with tab ids.
    case chromium
    /// Arc: windows and tabs with string ids, same commands.
    case arc
    /// Safari: tabs have no id; closed by window id and index after checking the URL.
    case safari

    /// nil when the browser has no scripting support for tabs (Firefox, Opera, Dia).
    public static func of(_ browser: BrowserDefinition) -> TabScripting? {
        switch browser.id {
        case "safari": .safari
        case "arc": .arc
        case "chrome", "brave", "edge", "vivaldi", "chromium": .chromium
        default: nil
        }
    }
}

/// Whether the app may send Apple Events to a browser.
public enum AutomationAccess: String, Sendable, Equatable {
    case allowed
    /// macOS has not asked yet; asking shows the system prompt once.
    case notDetermined
    case denied
    /// Apple Events need the target running; launching a browser just to read tabs is not done.
    case notRunning
    /// The browser has no scripting support for tabs.
    case unsupported
}

public enum BrowserTabError: Error, Equatable, Sendable, CustomStringConvertible {
    case notAllowed
    case notRunning
    case unsupported
    case failed(String)

    public var description: String {
        switch self {
        case .notAllowed: "CleanAnalog is not allowed to control this browser. Turn it on in System Settings > Privacy & Security > Automation."
        case .notRunning: "The browser is not running."
        case .unsupported: "This browser does not let other apps read its tabs."
        case .failed(let message): message
        }
    }

    /// Maps osascript's error text to a case. -1743: not authorized, -600: app not running.
    public static func from(scriptError text: String) -> BrowserTabError {
        if text.contains("-1743") || text.localizedCaseInsensitiveContains("not authori") { return .notAllowed }
        if text.contains("-600") || text.localizedCaseInsensitiveContains("isn't running") || text.localizedCaseInsensitiveContains("not running") {
            return .notRunning
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return .failed(trimmed.isEmpty ? "The browser did not answer." : trimmed)
    }
}

/// JavaScript for Automation (`osascript -l JavaScript`) scripts. They return JSON so titles
/// with tabs or newlines survive, and check `running()` first so a closed browser is never launched.
public enum BrowserTabScripts {
    /// Reads every tab of every window: `[{w: windowID, a: activeIndex, t: [[id, url, title], ...]}]`.
    /// argv[0] = bundle id.
    public static func read(_ scripting: TabScripting) -> String {
        switch scripting {
        case .chromium, .arc:
            return """
            function run(argv) {
              const app = Application(argv[0]);
              if (!app.running()) return "NOT_RUNNING";
              const out = [];
              for (const w of app.windows()) {
                let tabs;
                try { tabs = w.tabs; } catch (e) { continue; }
                let ids = [], urls = [], titles = [], active = 0;
                try { ids = tabs.id(); urls = tabs.url(); titles = tabs.title(); } catch (e) { continue; }
                try { const at = w.activeTab.id(); active = ids.indexOf(at) + 1; } catch (e) {}
                let wid = 0;
                try { wid = w.id(); } catch (e) {}
                out.push({ w: String(wid), a: active, t: ids.map((id, i) => [String(id), urls[i] || "", titles[i] || ""]) });
              }
              return JSON.stringify(out);
            }
            """
        case .safari:
            return """
            function run(argv) {
              const app = Application(argv[0]);
              if (!app.running()) return "NOT_RUNNING";
              const out = [];
              for (const w of app.windows()) {
                let urls = [], titles = [], active = 0, wid = 0;
                try { urls = w.tabs.url(); titles = w.tabs.name(); } catch (e) { continue; }
                try { active = w.currentTab.index(); } catch (e) {}
                try { wid = w.id(); } catch (e) {}
                out.push({ w: String(wid), a: active, t: urls.map((u, i) => [String(i + 1), u || "", titles[i] || ""]) });
              }
              return JSON.stringify(out);
            }
            """
        }
    }

    /// Closes tabs. argv[0] = bundle id, argv[1] = JSON `[[windowID, tabID, index, url], ...]`.
    /// Returns the number closed. Safari tabs are matched by index and URL, highest index first,
    /// so closing one does not shift the next.
    public static func close(_ scripting: TabScripting) -> String {
        switch scripting {
        case .chromium, .arc:
            return """
            function run(argv) {
              const app = Application(argv[0]);
              if (!app.running()) return "NOT_RUNNING";
              const wanted = JSON.parse(argv[1]);
              let closed = 0;
              for (const w of app.windows()) {
                let wid;
                try { wid = String(w.id()); } catch (e) { continue; }
                const mine = wanted.filter(x => x[0] === wid).map(x => x[1]);
                if (mine.length === 0) continue;
                const tabs = w.tabs();
                for (let i = tabs.length - 1; i >= 0; i--) {
                  try { if (mine.indexOf(String(tabs[i].id())) >= 0) { tabs[i].close(); closed++; } } catch (e) {}
                }
              }
              return String(closed);
            }
            """
        case .safari:
            return """
            function run(argv) {
              const app = Application(argv[0]);
              if (!app.running()) return "NOT_RUNNING";
              const wanted = JSON.parse(argv[1]);
              let closed = 0;
              for (const w of app.windows()) {
                let wid;
                try { wid = String(w.id()); } catch (e) { continue; }
                const mine = wanted.filter(x => x[0] === wid).sort((a, b) => b[2] - a[2]);
                for (const x of mine) {
                  try {
                    const t = w.tabs[x[2] - 1];
                    if (t.url() === x[3]) { t.close(); closed++; }
                  } catch (e) {}
                }
              }
              return String(closed);
            }
            """
        }
    }

    /// JSON for `close`'s argv[1].
    public static func closeArgument(_ tabs: [BrowserTab]) -> String {
        let rows: [[Any]] = tabs.map { [$0.windowID, $0.tabID, $0.index, $0.url] }
        guard let data = try? JSONSerialization.data(withJSONObject: rows),
              let text = String(data: data, encoding: .utf8) else { return "[]" }
        return text
    }

    /// Parses `read`'s output. Throws `.notRunning` for "NOT_RUNNING".
    public static func parse(_ output: String, browserID: String) throws -> [BrowserTab] {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if text == "NOT_RUNNING" { throw BrowserTabError.notRunning }
        guard let data = text.data(using: .utf8),
              let windows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw BrowserTabError.failed("The browser's answer could not be read.")
        }
        var result: [BrowserTab] = []
        for window in windows {
            let windowID = window["w"] as? String ?? (window["w"] as? NSNumber)?.stringValue ?? "0"
            let active = window["a"] as? Int ?? 0
            let tabs = window["t"] as? [[Any]] ?? []
            for (offset, row) in tabs.enumerated() where row.count >= 3 {
                let tabID = row[0] as? String ?? "\(offset + 1)"
                result.append(BrowserTab(browserID: browserID, windowID: windowID, tabID: tabID, index: offset + 1,
                                         title: row[2] as? String ?? "", url: row[1] as? String ?? "",
                                         isActive: offset + 1 == active))
            }
        }
        return result
    }
}

/// Groupings the Tabs list offers.
public enum TabAnalysis {
    /// Tabs that show a page already open in an earlier tab (first one kept), in list order.
    public static func duplicates(_ tabs: [BrowserTab]) -> [BrowserTab] {
        var seen = Set<String>()
        var result: [BrowserTab] = []
        for tab in tabs where !tab.url.isEmpty {
            if !seen.insert(tab.pageKey).inserted { result.append(tab) }
        }
        return result
    }

    /// Sites with the most tabs open, most first, then by name.
    public static func topSites(_ tabs: [BrowserTab], limit: Int = 5) -> [(host: String, count: Int)] {
        let counts = Dictionary(grouping: tabs, by: \.host).mapValues(\.count)
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(limit).map { (host: $0.key, count: $0.value) }
    }
}

/// Talks to running browsers. All calls block (Apple Events, `osascript`, `pluginkit`): call them
/// off the main actor. Nothing here launches a browser that is not already running.
public protocol BrowserAutomation: Sendable {
    /// Path of the installed app ("/Applications/Google Chrome.app"), nil when not installed.
    func appPath(bundleID: String) -> String?
    /// Pids of the running app (not its helpers).
    func runningPIDs(bundleID: String) -> [Int32]
    /// Whether Apple Events to the browser are allowed. `ask` shows the system prompt when
    /// macOS has not asked yet (blocks until the user answers).
    func access(bundleID: String, ask: Bool) -> AutomationAccess
    func tabs(_ browser: BrowserDefinition) throws -> [BrowserTab]
    /// Number of tabs actually closed.
    func close(_ tabs: [BrowserTab], in browser: BrowserDefinition) throws -> Int
    /// Opens pages again (Undo after closing tabs). Launches nothing that is not installed.
    func reopen(_ urls: [String], in browser: BrowserDefinition)
    /// Opens the browser's own extensions page in a new tab (Chromium browsers only).
    func openExtensionsPage(_ browser: BrowserDefinition) throws
    /// The process macOS holds responsible for `pid` (Safari for its WebKit processes).
    func responsiblePID(_ pid: Int32) -> Int32?
    /// Safari web extensions, content blockers and app extensions registered on this Mac.
    func safariExtensions() -> [BrowserExtension]
}

/// What one attempt to list a browser's tabs ended with.
public enum TabsReadOutcome: Sendable, Equatable {
    case tabs([BrowserTab])
    case access(AutomationAccess)
    case failed(String)
}

/// Reads a browser's tabs and keeps the answer consistent with the process list.
///
/// Apple Events sometimes answer "not running" (-600) for a browser that is running: right after
/// it started, while it is busy, or when several requests reach it at once. The process list is
/// the truth for "running", so such an answer is tried again a few times and then reported as
/// "did not answer", never as "not running".
public enum BrowserTabReader {
    public static func read(_ browser: BrowserDefinition, automation: BrowserAutomation, ask: Bool,
                            attempts: Int = 3, pause: Duration = .milliseconds(700)) async -> TabsReadOutcome {
        guard TabScripting.of(browser) != nil else { return .access(.unsupported) }
        for attempt in 1...max(1, attempts) {
            guard !automation.runningPIDs(bundleID: browser.bundleID).isEmpty else { return .access(.notRunning) }
            switch automation.access(bundleID: browser.bundleID, ask: ask) {
            case .allowed:
                do {
                    return .tabs(try automation.tabs(browser))
                } catch BrowserTabError.notAllowed {
                    return .access(.denied)
                } catch BrowserTabError.unsupported {
                    return .access(.unsupported)
                } catch BrowserTabError.failed(let message) {
                    return .failed(message)
                } catch BrowserTabError.notRunning {
                    // Contradicts the process list: try again below.
                } catch {
                    return .failed(error.localizedDescription)
                }
            case .notRunning:
                break   // Contradicts the process list: try again below.
            case let other:
                return .access(other)
            }
            if attempt < attempts { try? await Task.sleep(for: pause) }
        }
        // It may have quit between the tries.
        guard !automation.runningPIDs(bundleID: browser.bundleID).isEmpty else { return .access(.notRunning) }
        return .failed("\(browser.name) is running but did not answer the request for its tabs. Try again in a moment.")
    }
}
