import Foundation

/// The parts of a launchd property list that matter for the Startup Items screen
/// (`man launchd.plist`). Unknown keys are ignored.
public struct LaunchdPlist: Sendable, Hashable {
    public var label: String?
    public var program: String?
    public var programArguments: [String]
    /// Path relative to the app bundle (SMAppService plists use it instead of `Program`).
    public var bundleProgram: String?
    public var associatedBundleIdentifiers: [String]
    public var runAtLoad: Bool
    /// `KeepAlive` set to true or to a dictionary of conditions.
    public var keepAlive: Bool
    public var startInterval: Int?
    public var hasCalendarInterval: Bool
    /// `WatchPaths`, `QueueDirectories`, `Sockets`, `MachServices`, `StartOnMount`.
    public var hasOnDemandTriggers: Bool
    /// The plist's own `Disabled` key. launchctl overrides win over it.
    public var disabled: Bool

    public init(
        label: String? = nil,
        program: String? = nil,
        programArguments: [String] = [],
        bundleProgram: String? = nil,
        associatedBundleIdentifiers: [String] = [],
        runAtLoad: Bool = false,
        keepAlive: Bool = false,
        startInterval: Int? = nil,
        hasCalendarInterval: Bool = false,
        hasOnDemandTriggers: Bool = false,
        disabled: Bool = false
    ) {
        self.label = label
        self.program = program
        self.programArguments = programArguments
        self.bundleProgram = bundleProgram
        self.associatedBundleIdentifiers = associatedBundleIdentifiers
        self.runAtLoad = runAtLoad
        self.keepAlive = keepAlive
        self.startInterval = startInterval
        self.hasCalendarInterval = hasCalendarInterval
        self.hasOnDemandTriggers = hasOnDemandTriggers
        self.disabled = disabled
    }

    public enum ParseError: Error, Equatable, Sendable, CustomStringConvertible {
        case notAPropertyList
        case notADictionary

        public var description: String {
            switch self {
            case .notAPropertyList: "Not a readable property list"
            case .notADictionary: "Property list is not a dictionary"
            }
        }
    }

    /// Parses XML, binary or OpenStep plists.
    public static func parse(_ data: Data) throws -> LaunchdPlist {
        let object: Any
        do {
            object = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            throw ParseError.notAPropertyList
        }
        guard let dict = object as? [String: Any] else { throw ParseError.notADictionary }
        return LaunchdPlist(dictionary: dict)
    }

    public init(dictionary dict: [String: Any]) {
        self.init()
        label = dict["Label"] as? String
        program = dict["Program"] as? String
        programArguments = (dict["ProgramArguments"] as? [Any])?.compactMap { $0 as? String } ?? []
        bundleProgram = dict["BundleProgram"] as? String
        if let ids = dict["AssociatedBundleIdentifiers"] as? [Any] {
            associatedBundleIdentifiers = ids.compactMap { $0 as? String }
        } else if let id = dict["AssociatedBundleIdentifiers"] as? String {
            associatedBundleIdentifiers = [id]
        }
        runAtLoad = Self.bool(dict["RunAtLoad"]) ?? false
        if let flag = Self.bool(dict["KeepAlive"]) {
            keepAlive = flag
        } else if let conditions = dict["KeepAlive"] as? [String: Any] {
            // Conditional KeepAlive (SuccessfulExit, PathState...) still means "kept running".
            keepAlive = !conditions.isEmpty
        }
        startInterval = Self.int(dict["StartInterval"])
        hasCalendarInterval = dict["StartCalendarInterval"] != nil
        let triggers = ["WatchPaths", "QueueDirectories", "Sockets", "MachServices", "StartOnMount", "LaunchEvents"]
        hasOnDemandTriggers = triggers.contains { dict[$0] != nil }
        disabled = Self.bool(dict["Disabled"]) ?? false
    }

    /// The command launchd runs: `Program` wins, else the first `ProgramArguments` entry.
    public var executablePath: String? {
        if let program, !program.isEmpty { return program }
        return programArguments.first.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Arguments after the executable.
    /// ProgramArguments[0] is argv[0] in both forms (with or without `Program`).
    public var arguments: [String] {
        Array(programArguments.dropFirst())
    }

    public var schedule: RunSchedule {
        if keepAlive { return .always }
        if let startInterval { return .interval(startInterval) }
        if hasCalendarInterval { return .calendar }
        if runAtLoad { return .atLoad }
        if hasOnDemandTriggers { return .onDemand }
        return .onDemand
    }

    // Plist booleans arrive as Bool on macOS and sometimes as NSNumber on Linux.
    static func bool(_ value: Any?) -> Bool? {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.boolValue }
        if let s = value as? String { return ["true", "yes", "1"].contains(s.lowercased()) }
        return nil
    }

    static func int(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }
}

/// Parses `launchctl print-disabled <domain>`.
///
/// ```
/// disabled services = {
///     "com.example.agent" => disabled     (macOS 13+)
///     "com.example.other" => true         (older releases)
/// }
/// ```
public enum LaunchctlDisabledParser {
    /// label -> disabled. Labels not listed have no override.
    public static func parse(_ output: String) -> [String: Bool] {
        var result: [String: Bool] = [:]
        var inBlock = false
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("disabled services") && line.hasSuffix("{") {
                inBlock = true
                continue
            }
            if inBlock && line == "}" {
                inBlock = false
                continue
            }
            guard inBlock, let arrow = line.range(of: "=>") else { continue }
            var key = line[..<arrow.lowerBound].trimmingCharacters(in: .whitespaces)
            if key.hasPrefix("\""), key.hasSuffix("\""), key.count >= 2 {
                key = String(key.dropFirst().dropLast())
            }
            let value = line[arrow.upperBound...].trimmingCharacters(in: .whitespaces).lowercased()
            switch value {
            case "disabled", "true": result[key] = true
            case "enabled", "false": result[key] = false
            default: continue
            }
        }
        return result
    }
}

/// Where the signature lives for an executable: a program inside `X.app/Contents/MacOS/` is
/// checked as the whole `X.app` bundle, anything else as the file itself.
public enum CodeLocation {
    public static func signingTarget(for url: URL) -> URL {
        let parts = url.standardizedFileURL.pathComponents
        if let macOS = parts.lastIndex(of: "MacOS"), macOS >= 2,
           parts[macOS - 1] == "Contents", parts[macOS - 2].hasSuffix(".app") {
            return URL(fileURLWithPath: join(parts[...(macOS - 2)]), isDirectory: true)
        }
        return url
    }

    /// The innermost `.app` bundle containing `url`: the program's own bundle, so an updater
    /// nested inside its app ("X.app/Contents/Frameworks/X Updater.app") gets its own name.
    public static func innermostApp(of url: URL) -> URL? {
        let parts = url.standardizedFileURL.pathComponents
        guard let index = parts.lastIndex(where: { $0.hasSuffix(".app") }) else { return nil }
        return URL(fileURLWithPath: join(parts[...index]), isDirectory: true)
    }

    /// The outermost `.app` bundle containing `url`, if any. Used for the icon.
    public static func enclosingApp(of url: URL) -> URL? {
        let parts = url.standardizedFileURL.pathComponents
        guard let index = parts.firstIndex(where: { $0.hasSuffix(".app") }) else { return nil }
        return URL(fileURLWithPath: join(parts[...index]), isDirectory: true)
    }

    private static func join(_ parts: ArraySlice<String>) -> String {
        "/" + parts.filter { $0 != "/" }.joined(separator: "/")
    }
}
