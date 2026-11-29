import Foundation

/// Builds the Startup Items list from launchd plists, launchctl overrides and BTM records.
/// All inputs are injected (file system, file reader, signature checker), so the whole merge
/// logic runs in tests against `InMemoryFileSystem`.
public struct StartupScanner: Sendable {
    public struct Location: Sendable, Hashable {
        public let directory: URL
        public let kind: StartupItemKind

        public init(directory: URL, kind: StartupItemKind) {
            self.directory = directory
            self.kind = kind
        }
    }

    /// The three folders launchd reads plists from outside /System (PLAN.md, 2.5).
    public static func standardLocations(home: URL) -> [Location] {
        [
            Location(directory: home.appendingPathComponent("Library/LaunchAgents", isDirectory: true), kind: .userAgent),
            Location(directory: URL(fileURLWithPath: "/Library/LaunchAgents", isDirectory: true), kind: .globalAgent),
            Location(directory: URL(fileURLWithPath: "/Library/LaunchDaemons", isDirectory: true), kind: .daemon),
        ]
    }

    /// Where launchd looks for a relative `Program` (its default PATH).
    public static let searchPath = ["/usr/bin", "/bin", "/usr/sbin", "/sbin", "/usr/libexec"]

    public let fileSystem: FileSystem
    public let readFile: @Sendable (URL) throws -> Data
    public let signatures: CodeSignatureChecking
    public let locations: [Location]

    public init(
        fileSystem: FileSystem,
        readFile: @escaping @Sendable (URL) throws -> Data,
        signatures: CodeSignatureChecking,
        locations: [Location]? = nil
    ) {
        self.fileSystem = fileSystem
        self.readFile = readFile
        self.signatures = signatures
        self.locations = locations ?? StartupScanner.standardLocations(home: fileSystem.homeDirectory)
    }

    /// - Parameters:
    ///   - userOverrides: `launchctl print-disabled gui/<uid>` (agents).
    ///   - systemOverrides: `launchctl print-disabled system` (daemons).
    ///   - btm: records already filtered with `BTMDumpParser.relevant`.
    public func scan(userOverrides: [String: Bool], systemOverrides: [String: Bool], btm: [BTMRecord]) -> [StartupItem] {
        var items: [StartupItem] = []
        var legacyByPlist: [String: BTMRecord] = [:]
        for record in btm where record.category == .legacyAgent || record.category == .legacyDaemon {
            if let path = record.url?.path { legacyByPlist[path] = record }
        }

        for location in locations {
            let overrides = location.kind == .daemon ? systemOverrides : userOverrides
            for plistURL in plists(in: location.directory) {
                items.append(item(plistURL: plistURL, kind: location.kind, overrides: overrides, btm: legacyByPlist[plistURL.path]))
            }
        }

        for record in btm {
            switch record.category {
            case .loginItem: if let item = loginItem(record) { items.append(item) }
            case .appAgent, .appDaemon: if let item = appService(record) { items.append(item) }
            case .legacyAgent, .legacyDaemon, .other: continue
            }
        }
        return StartupScanner.uniqued(items).sorted(by: StartupScanner.order)
    }

    // MARK: launchd plists

    func plists(in directory: URL) -> [URL] {
        guard let children = try? fileSystem.contentsOfDirectory(at: directory) else { return [] }
        return children.filter { $0.pathExtension == "plist" && !$0.lastPathComponent.hasPrefix(".") }
    }

    func item(plistURL: URL, kind: StartupItemKind, overrides: [String: Bool], btm record: BTMRecord?) -> StartupItem {
        let fallbackLabel = plistURL.deletingPathExtension().lastPathComponent
        let plist: LaunchdPlist
        do {
            plist = try LaunchdPlist.parse(readFile(plistURL))
        } catch {
            let message = (error as? LaunchdPlist.ParseError)?.description ?? "Could not read the property list"
            return StartupItem(name: fallbackLabel, label: fallbackLabel, kind: kind, plistURL: plistURL,
                               isEnabled: !(overrides[fallbackLabel] ?? false), allowedInBackground: record?.isAllowed,
                               developer: record?.developerName, problem: message)
        }
        let label = plist.label ?? fallbackLabel

        var path = plist.executablePath ?? record?.executablePath
        if path == nil, let bundleProgram = plist.bundleProgram, let app = record?.url.flatMap(CodeLocation.enclosingApp) {
            path = app.appendingPathComponent(bundleProgram).path
        }
        let (executable, state) = resolve(path)
        let signature: SignatureInfo = state == .present ? executable.map { signatures.check(CodeLocation.signingTarget(for: $0)) } ?? .unknown : .unknown
        let app = executable.flatMap(CodeLocation.enclosingApp)

        return StartupItem(
            name: executable.flatMap(CodeLocation.innermostApp).map(StartupScanner.appName) ?? label,
            label: label,
            kind: kind,
            plistURL: plistURL,
            executableURL: executable,
            arguments: plist.arguments,
            schedule: plist.schedule,
            isEnabled: !(overrides[label] ?? plist.disabled),
            allowedInBackground: record?.isAllowed,
            executableState: state,
            signature: signature,
            developer: record?.developerName ?? signature.developer,
            bundleIdentifier: plist.associatedBundleIdentifiers.first ?? record?.bundleIdentifier,
            appURL: app
        )
    }

    /// Absolute path: checked on disk. Bare command: looked up in launchd's PATH, never reported
    /// as missing (we cannot be sure which PATH applies).
    func resolve(_ path: String?) -> (URL?, ExecutableState) {
        guard let path, !path.isEmpty else { return (nil, .unknown) }
        if path.hasPrefix("/") {
            let url = URL(fileURLWithPath: path)
            do {
                _ = try fileSystem.info(at: url)
                return (url, .present)
            } catch FileSystemError.notFound {
                return (url, .missing)
            } catch {
                return (url, .unknown)
            }
        }
        if path.hasPrefix("~") {
            return (URL(fileURLWithPath: fileSystem.expandTilde(path)), .unknown)
        }
        for dir in StartupScanner.searchPath {
            let candidate = URL(fileURLWithPath: dir).appendingPathComponent(path)
            if fileSystem.exists(candidate) { return (candidate, .present) }
        }
        return (nil, .unknown)
    }

    // MARK: BTM-only items

    func loginItem(_ record: BTMRecord) -> StartupItem? {
        guard let url = record.url, url.isFileURL else { return nil }
        let (_, state) = resolve(url.path)
        let signature: SignatureInfo = state == .present ? signatures.check(CodeLocation.signingTarget(for: url)) : .unknown
        let app = url.pathExtension == "app" ? url : CodeLocation.enclosingApp(of: url)
        let label = record.bundleIdentifier ?? record.identifier ?? url.path
        return StartupItem(
            name: record.name ?? app.map(StartupScanner.appName) ?? url.lastPathComponent,
            label: label,
            kind: .loginItem,
            executableURL: url,
            schedule: .atLogin,
            isEnabled: true,
            allowedInBackground: record.isAllowed,
            executableState: state,
            signature: signature,
            developer: record.developerName ?? signature.developer,
            bundleIdentifier: record.bundleIdentifier,
            appURL: app
        )
    }

    func appService(_ record: BTMRecord) -> StartupItem? {
        let plistURL = record.url.flatMap { $0.isFileURL ? $0 : nil }
        var plist: LaunchdPlist?
        if let plistURL { plist = try? LaunchdPlist.parse(readFile(plistURL)) }
        let app = plistURL.flatMap(CodeLocation.enclosingApp)
        var plistPath = plist?.executablePath
        if plistPath == nil, let bundleProgram = plist?.bundleProgram, let app {
            plistPath = app.appendingPathComponent(bundleProgram).path
        }
        // The BTM record can keep a versioned path from an older install while the plist points
        // through a stable link ("GoogleUpdater/Current/..."): the item is broken only when
        // neither exists.
        var (executable, state) = resolve(record.executablePath ?? plistPath)
        if state != .present, let plistPath, plistPath != record.executablePath {
            let alternative = resolve(plistPath)
            if alternative.1 == .present || executable == nil { (executable, state) = alternative }
        }
        let target = executable ?? app
        let signature: SignatureInfo = (state == .present || executable == nil) ? target.map { signatures.check(CodeLocation.signingTarget(for: $0)) } ?? .unknown : .unknown
        let label = plist?.label ?? record.identifier ?? record.name ?? "Unknown"
        return StartupItem(
            name: (executable.flatMap(CodeLocation.innermostApp) ?? app).map(StartupScanner.appName) ?? record.name ?? label,
            label: label,
            kind: .appService,
            plistURL: plistURL,
            executableURL: executable,
            arguments: plist?.arguments ?? [],
            schedule: plist?.schedule ?? .unknown,
            isEnabled: true,
            allowedInBackground: record.isAllowed,
            executableState: state,
            signature: signature,
            developer: record.developerName ?? signature.developer,
            bundleIdentifier: record.bundleIdentifier ?? plist?.associatedBundleIdentifiers.first,
            appURL: app
        )
    }

    // MARK: Helpers

    static func appName(_ app: URL) -> String {
        app.deletingPathExtension().lastPathComponent
    }

    /// Two plists can declare the same label; keep both rows with distinct ids.
    static func uniqued(_ items: [StartupItem]) -> [StartupItem] {
        var seen = Set<String>()
        return items.map { item in
            if seen.insert(item.id).inserted { return item }
            let copy = StartupItem(
                id: item.id + "@" + (item.plistURL?.path ?? item.executableURL?.path ?? UUID().uuidString),
                name: item.name, label: item.label, kind: item.kind, plistURL: item.plistURL,
                executableURL: item.executableURL, arguments: item.arguments, schedule: item.schedule,
                isEnabled: item.isEnabled, allowedInBackground: item.allowedInBackground,
                executableState: item.executableState, signature: item.signature, developer: item.developer,
                bundleIdentifier: item.bundleIdentifier, appURL: item.appURL, problem: item.problem
            )
            seen.insert(copy.id)
            return copy
        }
    }

    static func order(_ a: StartupItem, _ b: StartupItem) -> Bool {
        let sections = StartupSection.allCases
        let sa = sections.firstIndex(of: a.section) ?? 0
        let sb = sections.firstIndex(of: b.section) ?? 0
        if sa != sb { return sa < sb }
        let byName = a.name.localizedCaseInsensitiveCompare(b.name)
        if byName != .orderedSame { return byName == .orderedAscending }
        return a.id < b.id
    }
}
