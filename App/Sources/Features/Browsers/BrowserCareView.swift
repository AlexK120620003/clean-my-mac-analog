import CleanCoreKit
import CleanMacKit
import CleanUI
import SwiftUI

/// Browsers: per installed browser, its open tabs (with duplicates), the processes it runs and
/// what they use, its extensions, and its cache size (cleared on the Privacy screen).
struct BrowserCareView: View {
    @Environment(AppModel.self) private var app
    @State private var hoveredTab: BrowserTab.ID?
    @State private var hoveredProcess: Int32?

    private var model: BrowserCareModel { app.browserCare }

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            ModuleHeader("Browsers", subtitle: "Open tabs, memory, extensions and cache of the browsers on this Mac.", meta: meta) {
                if model.isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Button { Task { await model.reload() } } label: { Label("Refresh", systemImage: Symbol.rescan) }
                        .buttonStyle(CAButtonStyle(.secondary))
                }
            }
            if !model.hasLoaded {
                ScanProgressPanel(title: "Looking for browsers", progress: nil, counters: false)
                    .padding(.horizontal, Space.gutter)
                    .frame(maxHeight: .infinity, alignment: .top)
            } else if let entry = model.selected {
                browserPicker
                stats(entry)
                    .padding(.horizontal, Space.gutter)
                    .padding(.bottom, Space.m)
                sectionBar(entry)
                content(entry)
            } else {
                EmptyStateView(symbol: Symbol.browsers, title: "No browsers found",
                               message: "None of the browsers CleanAnalog knows (Safari, Chrome, Arc, Brave, Edge, Vivaldi, Opera, Firefox) is installed.")
            }
        }
        .onAppear { model.appear() }
        .onDisappear { model.disappear() }
        .confirmationDialog(quitTitle, isPresented: Binding(get: { model.pendingQuit != nil }, set: { if !$0 { model.pendingQuit = nil } }),
                            presenting: model.pendingQuit) { process in
            Button(process.kind == .main ? "Quit" : "Quit process", role: .destructive) { Task { await model.quit(process, app: app) } }
            Button("Cancel", role: .cancel) { model.pendingQuit = nil }
        } message: { process in
            Text(process.kind.quitEffect)
        }
    }

    private var quitTitle: String {
        guard let process = model.pendingQuit else { return "" }
        return process.kind == .main ? "Quit \(model.selected?.definition.name ?? "the browser")?" : "Quit \(process.entry.name)?"
    }

    private var meta: String? {
        guard model.hasLoaded else { return nil }
        let running = model.browsers.filter { model.usage(of: $0).isRunning }.count
        return "\(model.browsers.count) installed · \(running) running" + (app.env.isDemo ? " · demo data" : "")
    }

    // MARK: Picker and stats

    private var browserPicker: some View {
        @Bindable var model = model
        return HStack {
            SegmentedPill(model.browsers.map { entry in
                (entry.id, entry.definition.name, model.usage(of: entry).isRunning ? "circle.fill" : nil)
            }, selection: Binding(get: { model.selected?.id ?? "" }, set: { model.selectedID = $0 }))
            Spacer()
        }
        .padding(.horizontal, Space.gutter)
        .padding(.bottom, Space.m)
    }

    private func stats(_ entry: BrowserCareEntry) -> some View {
        let usage = model.usage(of: entry)
        let running = usage.isRunning
        let tabs = model.loadedTabs(of: entry)
        let duplicates = TabAnalysis.duplicates(tabs).count
        let tabValue: String = {
            if !running { return "–" }
            if case .loaded = model.tabsState(of: entry) { return "\(tabs.count)" }
            return "–"
        }()
        return HStack(spacing: Space.s) {
            StatTile(symbol: "square.on.square", label: "Open tabs", value: tabValue,
                     caption: running ? (duplicates > 0 ? "\(duplicates) duplicate\(duplicates == 1 ? "" : "s")" : tabCaption(entry)) : "Not running")
            StatTile(symbol: Symbol.memory, label: "Memory", value: running ? ByteFormat.string(usage.memoryBytes) : "–",
                     caption: running ? "\(usage.processes.count) processes" : "Not running")
            StatTile(symbol: Symbol.cpu, label: "CPU", value: running ? usage.cpu.map { "\(Int(($0 * 100).rounded())) %" } ?? "…" : "–",
                     caption: running ? "Share of one core" : "Not running")
            cacheTile(entry)
        }
    }

    private func tabCaption(_ entry: BrowserCareEntry) -> String {
        switch model.tabsState(of: entry) {
        case .loaded: "No duplicates"
        case .access(.unsupported): "Not readable"
        case .access(.denied), .access(.notDetermined): "Needs permission"
        case .failed: "No answer"
        case .idle, .loading, .access(.notRunning), .access(.allowed): "Reading…"
        }
    }

    private func cacheTile(_ entry: BrowserCareEntry) -> some View {
        StatTile(symbol: Symbol.disk, label: "Cache",
                 value: entry.cacheBytes.map(ByteFormat.string) ?? "–",
                 caption: entry.cacheBytes == nil ? (entry.dataUnreadable ? "Needs Full Disk Access" : "Not found") : "Clear it in Privacy")
            .overlay(alignment: .topTrailing) {
                if entry.cacheBytes != nil {
                    Button("Privacy") { app.selection = .privacy }
                        .buttonStyle(CAButtonStyle(.secondary, size: .small))
                        .help("Browser caches are cleared on the Privacy screen, together with history and cookies.")
                        .padding(8)
                }
            }
    }

    private func sectionBar(_ entry: BrowserCareEntry) -> some View {
        @Bindable var model = model
        return HStack(spacing: 8) {
            SegmentedPill([(BrowserCareModel.Section.tabs, "Tabs", nil), (.processes, "Processes", nil),
                           (.extensions, "Extensions (\(entry.extensions.count))", nil)], selection: $model.section)
            Spacer()
            switch model.section {
            case .tabs:
                if !TabAnalysis.duplicates(model.loadedTabs(of: entry)).isEmpty {
                    Button("Select duplicates") { model.selectDuplicates() }
                        .buttonStyle(CAButtonStyle(.secondary, size: .small))
                }
            case .extensions:
                if TabScripting.of(entry.definition) == .chromium, model.usage(of: entry).isRunning {
                    Button("Open \(entry.definition.name) extensions") { Task { await model.openExtensionsPage(app: app) } }
                        .buttonStyle(CAButtonStyle(.secondary, size: .small))
                }
            case .processes:
                EmptyView()
            }
        }
        .padding(.horizontal, Space.gutter)
        .padding(.bottom, Space.s)
    }

    @ViewBuilder
    private func content(_ entry: BrowserCareEntry) -> some View {
        switch model.section {
        case .tabs: tabsContent(entry)
        case .processes: processesContent(entry)
        case .extensions: extensionsContent(entry)
        }
    }

    // MARK: Tabs

    @ViewBuilder
    private func tabsContent(_ entry: BrowserCareEntry) -> some View {
        let name = entry.definition.name
        let state = model.tabsState(of: entry)
        // "Not running" from Apple Events while the process list shows the browser: the model is
        // already asking again, so this is still "reading".
        switch state == .access(.notRunning) && model.usage(of: entry).isRunning ? .loading : state {
        case .idle, .loading:
            ScanProgressPanel(title: "Asking \(name) for its tabs", progress: nil, counters: false)
                .padding(.horizontal, Space.gutter)
                .frame(maxHeight: .infinity, alignment: .top)
        case .access(.notRunning):
            EmptyStateView(symbol: Symbol.browsers, title: "\(name) is not running",
                           message: "Open \(name) to see its tabs here. CleanAnalog never starts a browser by itself.")
                .topHairline()
        case .access(.unsupported):
            EmptyStateView(symbol: "lock.slash", title: "\(name) keeps its tabs to itself",
                           message: "\(name) has no scripting support for tabs, so other apps cannot list or close them. Processes and extensions still work.")
                .topHairline()
        case .access(.notDetermined):
            EmptyStateView(symbol: "hand.raised", title: "Allow CleanAnalog to read \(name) tabs",
                           message: "macOS asks once whether CleanAnalog may control \(name). It is used only to list and close tabs you pick.",
                           actionTitle: "Allow access", action: { Task { await model.loadTabs(ask: true) } })
                .topHairline()
        case .access(.denied):
            VStack(spacing: 0) {
                PermissionCallout(title: "Automation is off.", message: "Turn on \(name) under CleanAnalog in Privacy & Security > Automation, then refresh.",
                                  action: model.openAutomationSettings)
                    .padding(.horizontal, Space.gutter)
                    .padding(.bottom, 14)
                EmptyStateView(symbol: "hand.raised.slash", title: "Tabs are not readable", message: "Processes and extensions do not need this permission.",
                               actionTitle: "Refresh", action: { Task { await model.loadTabs(ask: false) } })
                    .topHairline()
            }
        case .access(.allowed):
            EmptyView()
        case .failed(let message):
            ErrorStateView(title: "\(name) did not answer", message: message, retry: { Task { await model.loadTabs(ask: false) } })
                .topHairline()
        case .loaded(let list):
            if list.isEmpty {
                EmptyStateView(symbol: Symbol.checkCircle, title: "No open tabs", message: "\(name) has no open windows with tabs.")
                    .topHairline()
            } else {
                tabsList(list, entry: entry)
            }
        }
    }

    private func tabsList(_ list: [BrowserTab], entry: BrowserCareEntry) -> some View {
        let duplicates = Set(TabAnalysis.duplicates(list).map(\.id))
        let windows = Set(list.map(\.windowID)).count
        let sites = TabAnalysis.topSites(list, limit: 4).filter { $0.count > 1 }
        return VStack(spacing: 0) {
            TableHeader(columns: [Column("Tab"), Column("Site", 190), Column("Window", 70, .trailing)], leadingInset: 15)
                .topHairline()
            ScrollView {
                LazyVStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Text("\(list.count) tabs in \(windows) window\(windows == 1 ? "" : "s")")
                            .font(Typo.caption2).foregroundStyle(Palette.textTertiary)
                        Spacer()
                        ForEach(sites, id: \.host) { site in
                            Button("\(site.host) · \(site.count)") { model.selectSite(site.host) }
                                .buttonStyle(CAButtonStyle(.secondary, size: .small))
                                .help("Select every \(site.host) tab")
                        }
                    }
                    .padding(.horizontal, Space.l)
                    .frame(height: 32)
                    ForEach(list) { tabRow($0, isDuplicate: duplicates.contains($0.id), windowNumber: windowNumber($0, in: list)) }
                }
            }
            SelectionFooter(
                summary: Text("Selected ") + Text(model.selection.count == 1 ? "1 tab" : "\(model.selection.count) tabs").fontWeight(.medium),
                note: app.settings.dryRun ? "Dry run is on: nothing will be closed. Turn it off in Settings."
                    : "Closed pages can be opened again with Undo.",
                noteSymbol: app.settings.dryRun ? "eye" : "arrow.uturn.backward"
            ) {
                Button { Task { await model.closeSelected(app: app) } } label: { Label("Close tabs", systemImage: "xmark.square") }
                    .buttonStyle(CAButtonStyle(.primary, size: .large))
                    .disabled(model.selection.isEmpty || model.busy)
            }
        }
    }

    private func windowNumber(_ tab: BrowserTab, in list: [BrowserTab]) -> Int {
        var order: [String] = []
        for t in list where !order.contains(t.windowID) { order.append(t.windowID) }
        return (order.firstIndex(of: tab.windowID) ?? 0) + 1
    }

    private func tabRow(_ tab: BrowserTab, isDuplicate: Bool, windowNumber: Int) -> some View {
        let selected = model.selection.contains(tab.id)
        return HoverRow(minHeight: 40, selected: selected) {
            CACheckbox(isOn: selected) { model.toggle(tab) }
            Image(systemName: tab.isInternal ? "gearshape" : "globe").foregroundStyle(Palette.viz1).frame(width: 20)
            HStack(spacing: 6) {
                Text(tab.title.isEmpty ? tab.url : tab.title).lineLimit(1).truncationMode(.tail)
                if isDuplicate { Tag(text: "Duplicate", symbol: "square.on.square", tint: Palette.riskReview, background: Palette.riskReviewSoft) }
                if tab.isActive { Tag(text: "Active") }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(tab.url)
            Text(tab.host).font(Typo.caption).foregroundStyle(Palette.textSecondary).lineLimit(1).frame(width: 190, alignment: .leading)
            Text("\(windowNumber)").font(Typo.caption).monospacedDigit().foregroundStyle(Palette.textTertiary).frame(width: 70, alignment: .trailing)
        }
        .font(Typo.body)
        .onTapGesture { model.toggle(tab) }
        .contextMenu {
            Button("Copy link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(tab.url, forType: .string)
            }
            Button("Select all \(tab.host) tabs") { model.selectSite(tab.host) }
        }
    }

    // MARK: Processes

    @ViewBuilder
    private func processesContent(_ entry: BrowserCareEntry) -> some View {
        let usage = model.usage(of: entry)
        if !usage.isRunning {
            EmptyStateView(symbol: Symbol.browsers, title: "\(entry.definition.name) is not running",
                           message: "Its processes show up here while it runs.")
                .topHairline()
        } else {
            VStack(spacing: 0) {
                TableHeader(columns: [Column("Process"), Column("Kind", 160), Column("CPU", 60, .trailing), Column("Memory", 80, .trailing),
                                      Column("", 70, .trailing)])
                    .topHairline()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        kindSummary(usage)
                        ForEach(usage.processes) { processRow($0) }
                    }
                }
                InfoCallout(processNote(entry), symbol: "info.circle")
                    .padding(.horizontal, Space.gutter)
                    .padding(.vertical, Space.s)
            }
        }
    }

    private func processNote(_ entry: BrowserCareEntry) -> String {
        entry.definition.engine == .safari
            ? "Safari pages run in WebKit processes shared with Safari only. macOS does not say which tab uses which process."
            : "\(entry.definition.name) runs pages and extensions in separate helper processes. macOS does not say which tab uses which one; the browser's own Task Manager does."
    }

    private func kindSummary(_ usage: BrowserUsage) -> some View {
        HStack(spacing: 14) {
            ForEach(BrowserProcessKind.allCases, id: \.self) { kind in
                let count = usage.processes(kind).count
                if count > 0 {
                    Text("\(kind.title): \(count), \(ByteFormat.string(usage.memory(kind)))")
                }
            }
            Spacer()
        }
        .font(Typo.caption2)
        .foregroundStyle(Palette.textTertiary)
        .padding(.horizontal, Space.l)
        .frame(height: 30)
    }

    private func processRow(_ process: BrowserProcess) -> some View {
        let p = process.entry
        let hovered = hoveredProcess == p.pid
        return HStack(spacing: 12) {
            Text(p.name).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                .help("pid \(p.pid)" + (p.executablePath.map { "\n\($0)" } ?? ""))
            Text(process.kind.title).font(Typo.caption).foregroundStyle(Palette.textSecondary).frame(width: 160, alignment: .leading)
            Text(p.cpu.map { String(format: "%.1f", $0 * 100) } ?? "–").monospacedDigit().frame(width: 60, alignment: .trailing)
            Text(p.memoryBytes.map(ByteFormat.string) ?? "–").monospacedDigit().frame(width: 80, alignment: .trailing)
            Button(process.kind == .main ? "Quit" : "End") { model.requestQuit(process) }
                .buttonStyle(CAButtonStyle(.secondary, size: .small))
                .help(process.kind.quitEffect)
                .opacity(hovered ? 1 : 0)
                .frame(width: 70, alignment: .trailing)
        }
        .font(Typo.body)
        .padding(.horizontal, Space.l)
        .frame(height: 34)
        .background(hovered ? Palette.fillTrack : .clear)
        .bottomHairline()
        .onHover { inside in
            if inside { hoveredProcess = p.pid } else if hoveredProcess == p.pid { hoveredProcess = nil }
        }
    }

    // MARK: Extensions

    @ViewBuilder
    private func extensionsContent(_ entry: BrowserCareEntry) -> some View {
        if entry.extensions.isEmpty {
            if entry.dataUnreadable && entry.definition.engine != .safari {
                VStack(spacing: 0) {
                    if app.fullDiskAccess != .granted {
                        PermissionCallout(message: "macOS hides \(entry.definition.name)'s profile folder. Allow Full Disk Access to list its extensions.",
                                          action: app.openFullDiskAccess)
                            .padding(.horizontal, Space.gutter)
                            .padding(.bottom, 14)
                    }
                    EmptyStateView(symbol: "lock", title: "Extensions are not readable", message: "The profile folder could not be listed.")
                        .topHairline()
                }
            } else {
                EmptyStateView(symbol: Symbol.checkCircle, title: "No extensions", message: "\(entry.definition.name) has no extensions installed.")
                    .topHairline()
            }
        } else {
            let list = entry.extensions.sorted { a, b in
                let (onA, onB) = (a.isEnabled ?? true, b.isEnabled ?? true)
                return onA != onB ? onA : a.sizeBytes > b.sizeBytes
            }
            let profiles = Set(list.map(\.profile)).count
            VStack(spacing: 0) {
                TableHeader(columns: [Column("Extension"), Column(profiles > 1 ? "Profile" : "Version", 120), Column("Access", 120),
                                      Column("State", 80), Column("Size", 80, .trailing)], leadingInset: 0)
                    .topHairline()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(list) { extensionRow($0, showProfile: profiles > 1) }
                    }
                }
                InfoCallout(extensionNote(entry), symbol: "info.circle")
                    .padding(.horizontal, Space.gutter)
                    .padding(.vertical, Space.s)
            }
        }
    }

    private func extensionNote(_ entry: BrowserCareEntry) -> String {
        switch entry.definition.engine {
        case .safari: "Safari extensions come with apps. Turn them on or off in Safari > Settings > Extensions; remove one by removing its app."
        case .firefox: "Remove or turn off add-ons in Firefox > Add-ons and Themes. Firefox would restore files deleted behind its back."
        case .chromium: "Remove or turn off extensions on the browser's extensions page. With sync on, files deleted from disk come back."
        }
    }

    private func extensionRow(_ ext: BrowserExtension, showProfile: Bool) -> some View {
        HoverRow(minHeight: 40) {
            Image(systemName: ext.kind == .theme ? "paintpalette" : ext.kind == .app ? "app" : "puzzlepiece.extension")
                .foregroundStyle(Palette.viz1).frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(ext.name).lineLimit(1)
                if let app = ext.containingApp {
                    Text(app).font(Typo.caption2).foregroundStyle(Palette.textTertiary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(ext.extensionID)
            Text(showProfile ? ext.profile : (ext.version ?? "–")).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                .lineLimit(1).frame(width: 120, alignment: .leading)
            Group {
                if ext.hasAllSitesAccess {
                    Tag(text: "All websites", symbol: "exclamationmark.triangle", tint: Palette.riskReview, background: Palette.riskReviewSoft)
                        .help("Can read and change data on every website you visit.")
                } else {
                    Text(ext.browserID == "safari" ? "Set in Safari" : "Limited").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                }
            }
            .frame(width: 120, alignment: .leading)
            Text(ext.isEnabled.map { $0 ? "On" : "Off" } ?? "–").font(Typo.caption)
                .foregroundStyle(ext.isEnabled == false ? Palette.textTertiary : Palette.textSecondary)
                .frame(width: 80, alignment: .leading)
            Text(ext.sizeBytes > 0 ? ByteFormat.string(ext.sizeBytes) : "–").monospacedDigit().frame(width: 80, alignment: .trailing)
        }
        .font(Typo.body)
        .contextMenu {
            if let url = ext.url { Button("Reveal in Finder") { Finder.reveal([url]) } }
            Button("Copy ID") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(ext.extensionID, forType: .string)
            }
        }
    }
}
