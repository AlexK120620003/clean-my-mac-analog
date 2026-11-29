import Foundation

/// Finds newer versions of installed apps (WP9, PLAN.md section 2: "Обновления приложений").
///
/// Three sources, checked in parallel:
/// - Sparkle: the app's SUFeedURL appcast, compared like Sparkle does (build number first).
/// - Homebrew: `brew outdated --cask --greedy`, then checked against the bundle's own version,
///   because apps that update themselves leave Homebrew's record behind.
/// - App Store: `mas outdated` when installed, otherwise Apple's public lookup API.
///
/// One row per app. When two sources know the same app, the one whose action keeps the app's
/// installer consistent wins: App Store, then Homebrew, then Sparkle.
public struct UpdateChecker: Sendable {
    public let sparkle: SparkleInfoReading
    public let fetcher: FeedFetching
    public let homebrew: HomebrewUpdateService?
    public let mas: MasService?
    /// "27.2". Appcast items that need a newer macOS are skipped.
    public let osVersion: String
    /// Two-letter App Store region for the lookup API.
    public let country: String?
    /// Run `brew update` before `brew outdated`.
    public let refreshHomebrew: Bool
    public let concurrency: Int

    public init(
        sparkle: SparkleInfoReading,
        fetcher: FeedFetching,
        homebrew: HomebrewUpdateService?,
        mas: MasService?,
        osVersion: String,
        country: String? = nil,
        refreshHomebrew: Bool = true,
        concurrency: Int = 6
    ) {
        self.sparkle = sparkle
        self.fetcher = fetcher
        self.homebrew = homebrew
        self.mas = mas
        self.osVersion = osVersion
        self.country = country
        self.refreshHomebrew = refreshHomebrew
        self.concurrency = max(1, concurrency)
    }

    enum Job: Sendable {
        case sparkle(InstalledApp, SparkleAppInfo)
        case homebrew([InstalledApp])
        case mas([InstalledApp])
        case appStoreLookup(InstalledApp)
    }

    struct JobResult: Sendable {
        var updates: [AppUpdate] = []
        var problem: UpdateSourceProblem?
        /// Sparkle feed that could not be read (aggregated into one problem).
        var unreachableFeed: String?
        /// Set by the Homebrew job, which may replace Sparkle rows of cask apps.
        var isHomebrew = false
    }

    /// Which checks will run for these apps. Exposed for tests and the progress counter.
    func jobs(for apps: [InstalledApp]) -> [Job] {
        let candidates = apps.filter { !$0.isProtected && $0.source != .apple }
        var jobs: [Job] = []
        for app in candidates where app.source != .appStore {
            if let info = sparkle.sparkleInfo(for: app) { jobs.append(.sparkle(app, info)) }
        }
        let casks = candidates.filter { $0.homebrewCask != nil }
        if let homebrew, homebrew.isAvailable, !casks.isEmpty { jobs.append(.homebrew(casks)) }
        let storeApps = candidates.filter { $0.source == .appStore }
        if !storeApps.isEmpty {
            if let mas, mas.isAvailable {
                jobs.append(.mas(storeApps))
            } else {
                jobs.append(contentsOf: storeApps.map(Job.appStoreLookup))
            }
        }
        return jobs
    }

    public func check(apps: [InstalledApp]) -> AsyncStream<UpdateCheckEvent> {
        let checker = self
        return AsyncStream { continuation in
            let task = Task {
                await checker.run(apps: apps, continuation)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Runs the whole check and returns the summary (CLI, tests).
    public func checkToCompletion(apps: [InstalledApp]) async -> UpdateCheckSummary {
        var summary: UpdateCheckSummary?
        for await event in check(apps: apps) {
            if case let .finished(s) = event { summary = s }
        }
        return summary ?? UpdateCheckSummary(updates: [], problems: [], checkedCounts: [:], finishedAt: Date())
    }

    private func run(apps: [InstalledApp], _ continuation: AsyncStream<UpdateCheckEvent>.Continuation) async {
        let jobs = jobs(for: apps)
        var counts: [UpdateSource: Int] = [:]
        for job in jobs {
            switch job {
            case .sparkle: counts[.sparkle, default: 0] += 1
            case let .homebrew(casks): counts[.homebrew, default: 0] += casks.count
            case let .mas(store): counts[.appStore, default: 0] += store.count
            case .appStoreLookup: counts[.appStore, default: 0] += 1
            }
        }
        continuation.yield(.progress(done: 0, total: jobs.count))

        var best: [String: AppUpdate] = [:]
        var problems: [UpdateSourceProblem] = []
        var unreachable: [String] = []
        var done = 0
        // Sparkle rows of Homebrew casks wait for the Homebrew job, so a row does not show up as
        // Sparkle and then jump to Homebrew halfway through the check.
        var homebrewPending = jobs.contains { if case .homebrew = $0 { true } else { false } }
        var held: Set<String> = []
        let checker = self
        await withTaskGroup(of: JobResult.self) { group in
            var iterator = jobs.makeIterator()
            func addNext() -> Bool {
                guard let job = iterator.next() else { return false }
                group.addTask {
                    if Task.isCancelled { return JobResult() }
                    return await checker.perform(job)
                }
                return true
            }
            for _ in 0..<concurrency {
                if !addNext() { break }
            }
            while let result = await group.next() {
                done += 1
                for update in result.updates where Self.prefer(update, over: best[update.id]) {
                    best[update.id] = update
                    if homebrewPending, update.source == .sparkle, update.app.homebrewCask != nil {
                        held.insert(update.id)
                    } else {
                        held.remove(update.id)
                        continuation.yield(.found(update))
                    }
                }
                if result.isHomebrew {
                    homebrewPending = false
                    for id in held.sorted() { if let update = best[id] { continuation.yield(.found(update)) } }
                    held = []
                }
                if let problem = result.problem {
                    problems.append(problem)
                    continuation.yield(.problem(problem))
                }
                if let feed = result.unreachableFeed { unreachable.append(feed) }
                continuation.yield(.progress(done: done, total: jobs.count))
                _ = addNext()
            }
        }
        for id in held.sorted() { if let update = best[id] { continuation.yield(.found(update)) } }
        if !unreachable.isEmpty {
            let names = unreachable.sorted().prefix(3).joined(separator: ", ")
            let more = unreachable.count > 3 ? " and \(unreachable.count - 3) more" : ""
            let problem = UpdateSourceProblem(source: .sparkle, message: "Could not read the update feed of \(names)\(more).")
            problems.append(problem)
            continuation.yield(.problem(problem))
        }
        let updates = best.values.sorted { $0.app.name.localizedCaseInsensitiveCompare($1.app.name) == .orderedAscending }
        continuation.yield(.finished(UpdateCheckSummary(updates: updates, problems: problems, checkedCounts: counts, finishedAt: Date())))
    }

    static func priority(_ source: UpdateSource) -> Int {
        switch source {
        case .appStore: 3
        case .homebrew: 2
        case .sparkle: 1
        }
    }

    static func prefer(_ new: AppUpdate, over old: AppUpdate?) -> Bool {
        guard let old else { return true }
        return priority(new.source) > priority(old.source)
    }

    // MARK: Jobs

    func perform(_ job: Job) async -> JobResult {
        switch job {
        case let .sparkle(app, info): await checkSparkle(app, info)
        case let .homebrew(apps): await checkHomebrew(apps)
        case let .mas(apps): await checkMas(apps)
        case let .appStoreLookup(app): await lookUpAppStore(app)
        }
    }

    func checkSparkle(_ app: InstalledApp, _ info: SparkleAppInfo) async -> JobResult {
        guard let data = try? await fetcher.fetch(info.feedURL) else {
            return JobResult(unreachableFeed: app.name)
        }
        let items = AppcastParser.parse(data)
        guard let item = AppcastParser.bestItem(in: items, osVersion: osVersion) else {
            return items.isEmpty ? JobResult(unreachableFeed: app.name) : JobResult()
        }
        guard let update = Self.sparkleUpdate(app: app, info: info, item: item) else { return JobResult() }
        return JobResult(updates: [update])
    }

    /// Sparkle's rule: the appcast build (`sparkle:version`) against CFBundleVersion. When the
    /// short versions say the "update" is older, it is skipped anyway.
    static func sparkleUpdate(app: InstalledApp, info: SparkleAppInfo, item: AppcastItem) -> AppUpdate? {
        let installedShort = info.shortVersion ?? app.version
        let isNewer: Bool
        if let build = item.version, let installedBuild = info.bundleVersion ?? installedShort {
            isNewer = VersionComparator.isNewer(build, than: installedBuild)
        } else if let short = item.shortVersion, let installedShort {
            isNewer = VersionComparator.isNewer(short, than: installedShort)
        } else {
            return nil
        }
        guard isNewer else { return nil }
        if let short = item.shortVersion, let installedShort, VersionComparator.compare(short, installedShort) < 0 { return nil }

        var installed = installedShort ?? info.bundleVersion ?? "?"
        var available = item.displayVersion ?? "?"
        // Same marketing version, newer build: show the builds so the row is not "1.2 → 1.2".
        if VersionComparator.compare(installed, available) == 0, let build = item.version, let installedBuild = info.bundleVersion,
           build != available || installedBuild != installed {
            installed += " (\(installedBuild))"
            available += " (\(build))"
        }
        return AppUpdate(app: app, installedVersion: installed, availableVersion: available, source: .sparkle,
                         releaseNotes: item.notes, releaseNotesURL: item.releaseNotesURL)
    }

    func checkHomebrew(_ apps: [InstalledApp]) async -> JobResult {
        guard let homebrew else { return JobResult() }
        if refreshHomebrew { _ = await homebrew.refresh() }
        let result = await homebrew.outdatedCasks()
        guard result.succeeded, let casks = try? HomebrewOutdatedParser.parse(result.output) else {
            return JobResult(problem: UpdateSourceProblem(source: .homebrew, message: "brew outdated failed: \(Self.lastLine(result.output))"),
                             isHomebrew: true)
        }
        return JobResult(updates: Self.homebrewUpdates(casks, apps: apps), isHomebrew: true)
    }

    static func homebrewUpdates(_ casks: [HomebrewOutdatedCask], apps: [InstalledApp]) -> [AppUpdate] {
        var updates: [AppUpdate] = []
        for cask in casks {
            guard let available = VersionComparator.caskDisplayVersion(cask.currentVersion) else { continue }
            for app in apps where app.homebrewCask?.token == cask.token {
                let recorded = cask.installedVersions.compactMap(VersionComparator.caskDisplayVersion).first
                guard let installed = app.version ?? recorded else { continue }
                // The bundle already has this version: the app updated itself, Homebrew's record is stale.
                guard VersionComparator.isNewer(available, than: installed) else { continue }
                updates.append(AppUpdate(app: app, installedVersion: installed, availableVersion: available, source: .homebrew,
                                         caskToken: cask.token))
            }
        }
        return updates
    }

    func checkMas(_ apps: [InstalledApp]) async -> JobResult {
        guard let mas else { return JobResult() }
        let result = await mas.outdated()
        guard result.succeeded else {
            return JobResult(problem: UpdateSourceProblem(source: .appStore, message: "mas outdated failed: \(Self.lastLine(result.output))"))
        }
        return JobResult(updates: Self.masUpdates(MasOutdatedParser.parse(result.output), apps: apps))
    }

    /// mas reports App Store IDs and names, not bundle IDs, so rows are matched by name.
    static func masUpdates(_ outdated: [MasOutdatedApp], apps: [InstalledApp]) -> [AppUpdate] {
        outdated.compactMap { entry in
            let name = entry.name.lowercased()
            guard let app = apps.first(where: { ([$0.name] + $0.alternateNames).contains { $0.lowercased() == name } }) else { return nil }
            return AppUpdate(app: app, installedVersion: app.version ?? entry.installedVersion, availableVersion: entry.availableVersion,
                             source: .appStore, releaseNotesURL: URL(string: "https://apps.apple.com/app/id\(entry.appID)"),
                             appStoreID: entry.appID)
        }
    }

    func lookUpAppStore(_ app: InstalledApp) async -> JobResult {
        guard let installed = app.version, let url = AppStoreLookup.url(bundleID: app.bundleID, country: country),
              let data = try? await fetcher.fetch(url) else { return JobResult() }
        let match = AppStoreLookup.parse(data).first { $0.bundleID.caseInsensitiveCompare(app.bundleID) == .orderedSame }
        guard let match, VersionComparator.isNewer(match.version, than: installed) else { return JobResult() }
        if let min = match.minimumOSVersion, VersionComparator.compare(osVersion, min) < 0 { return JobResult() }
        return JobResult(updates: [AppUpdate(app: app, installedVersion: installed, availableVersion: match.version, source: .appStore,
                                             releaseNotes: match.releaseNotes, releaseNotesURL: match.pageURL, appStoreID: match.trackID)])
    }

    static func lastLine(_ output: String) -> String {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let line = lines.last { $0.hasPrefix("Error") } ?? lines.last ?? "no output"
        return String(line.prefix(200))
    }
}
