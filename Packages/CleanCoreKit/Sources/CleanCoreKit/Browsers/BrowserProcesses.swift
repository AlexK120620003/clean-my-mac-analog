import Foundation

// Browser Care: which processes belong to a browser and what each one does.

/// What a browser process is for, from its name. Chromium names its helpers
/// "<Browser> Helper (Renderer)", Safari runs WebKit XPC services, Firefox runs "plugin-container".
public enum BrowserProcessKind: String, Sendable, CaseIterable, Hashable {
    /// The browser itself (windows, tabs list, profile).
    case main
    /// Web pages and extensions. Usually one per site or tab.
    case renderer
    /// Graphics and video decoding.
    case gpu
    /// Plug-ins and media helpers.
    case plugin
    /// Network, storage, audio and other services.
    case utility

    public var title: String {
        switch self {
        case .main: "Browser"
        case .renderer: "Pages and extensions"
        case .gpu: "Graphics"
        case .plugin: "Plug-ins"
        case .utility: "Services"
        }
    }

    /// What happens when this kind of process is quit, shown before the user confirms.
    public var quitEffect: String {
        switch self {
        case .main: "Quits the browser. It asks to save anything unsaved first."
        case .renderer: "Pages that use this process show an error until you reload them."
        case .gpu: "The browser starts a new graphics process. The screen may flicker."
        case .plugin: "Media or plug-in content on open pages stops until you reload them."
        case .utility: "The browser restarts the service. Downloads or sounds in progress may stop."
        }
    }

    public static func classify(name: String, isMain: Bool) -> BrowserProcessKind {
        if isMain { return .main }
        let n = name.lowercased()
        if n.contains("renderer") || n.contains("webcontent") || n.contains("web content") || n.contains("plugin-container") { return .renderer }
        if n.contains("(gpu)") || n.contains(".gpu") || n.contains("gpu helper") || n.contains("gpu process") { return .gpu }
        if n.contains("(plugin)") || n.contains("plugin") { return .plugin }
        return .utility
    }
}

/// One process of a browser.
public struct BrowserProcess: Sendable, Equatable, Identifiable {
    public let entry: ProcessEntry
    public let kind: BrowserProcessKind
    public var id: Int32 { entry.pid }

    public init(entry: ProcessEntry, kind: BrowserProcessKind) {
        self.entry = entry
        self.kind = kind
    }
}

/// Totals for one browser at one moment.
public struct BrowserUsage: Sendable, Equatable {
    public let processes: [BrowserProcess]

    public init(processes: [BrowserProcess]) {
        self.processes = processes
    }

    public var isRunning: Bool { processes.contains { $0.kind == .main } }
    /// Sum of physical footprint; processes macOS hides from us are left out.
    public var memoryBytes: Int64 { processes.compactMap(\.entry.memoryBytes).reduce(0, +) }
    /// Share of one core (1.0 = 100 %). nil until two samples were taken.
    public var cpu: Double? {
        let values = processes.compactMap(\.entry.cpu)
        return values.isEmpty ? nil : values.reduce(0, +)
    }

    public func processes(_ kind: BrowserProcessKind) -> [BrowserProcess] { processes.filter { $0.kind == kind } }

    public func memory(_ kind: BrowserProcessKind) -> Int64 { processes(kind).compactMap(\.entry.memoryBytes).reduce(0, +) }
}

/// Picks a browser's processes out of the full process list.
///
/// A process belongs to the browser when its executable lives inside the browser's app bundle
/// (Chromium and Firefox helpers), or when macOS says the browser is responsible for it
/// (Safari's WebKit processes live in /System and are only tied to Safari that way).
public enum BrowserProcessMatcher {
    public static func usage(appPath: String, mainPIDs: Set<Int32>, processes: [ProcessEntry],
                             responsiblePID: (Int32) -> Int32?) -> BrowserUsage {
        let bundlePrefix = appPath.hasSuffix("/") ? appPath : appPath + "/"
        var result: [BrowserProcess] = []
        for process in processes {
            let isMain = mainPIDs.contains(process.pid)
            let insideBundle = process.executablePath?.hasPrefix(bundlePrefix) == true
            let responsible = !isMain && !insideBundle ? responsiblePID(process.pid).map { mainPIDs.contains($0) } ?? false : false
            guard isMain || insideBundle || responsible else { continue }
            result.append(BrowserProcess(entry: process, kind: BrowserProcessKind.classify(name: process.name, isMain: isMain)))
        }
        // Main first, then the heaviest.
        result.sort { lhs, rhs in
            if (lhs.kind == .main) != (rhs.kind == .main) { return lhs.kind == .main }
            return (lhs.entry.memoryBytes ?? -1) > (rhs.entry.memoryBytes ?? -1)
        }
        return BrowserUsage(processes: result)
    }
}
