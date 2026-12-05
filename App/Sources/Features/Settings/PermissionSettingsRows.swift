import AppKit
import CleanCoreKit
import CleanMacKit
import CleanUI
import SwiftUI

/// Settings > Permissions. Full Disk Access, Automation (per browser) and administrator tasks.
///
/// Automation is not one switch: macOS keeps a decision for each pair "CleanAnalog -> target app",
/// and CleanAnalog only sends Apple Events to browsers (to list and close tabs). A decision can
/// only be read or asked for while that browser is running. Administrator tasks have no lasting
/// permission at all: every task shows the macOS password prompt, so that row is informational.
struct PermissionSettingsRows: View {
    @Environment(AppModel.self) private var app
    @State private var browsers: [BrowserAccess] = []
    @State private var asking = false

    struct BrowserAccess: Equatable {
        let name: String
        let bundleID: String
        let access: AutomationAccess
    }

    var body: some View {
        Group {
            row("Full Disk Access", state: app.fullDiskAccess.rowState,
                detail: "Needed for Mail, Safari, the Trash and iOS backups",
                action: app.fullDiskAccess == .granted ? nil : ("Fix…", { app.openFullDiskAccess() }))
            row("Automation", state: automationState, detail: automationDetail, action: automationAction)
            row("Administrator tasks", state: .perTask,
                detail: "No lasting permission exists. macOS asks for your password each time a task needs it, and CleanAnalog only runs a fixed list of commands.",
                action: nil)
        }
        .task(id: app.env.isDemo) { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
    }

    // MARK: Automation

    private var running: [BrowserAccess] { browsers.filter { $0.access != .notRunning } }
    private var denied: [BrowserAccess] { browsers.filter { $0.access == .denied } }
    private var undecided: [BrowserAccess] { browsers.filter { $0.access == .notDetermined } }
    private var allowed: [BrowserAccess] { browsers.filter { $0.access == .allowed } }

    private var automationState: RowState {
        if asking { return .working }
        if !denied.isEmpty { return .denied }
        if !undecided.isEmpty { return .notAsked }
        if !allowed.isEmpty { return .granted }
        return browsers.isEmpty ? .notNeeded : .notAsked
    }

    private var automationDetail: String {
        if browsers.isEmpty {
            return "Used only to list and close browser tabs. No browser that supports it is installed."
        }
        var parts: [String] = []
        if !allowed.isEmpty { parts.append("Allowed: " + names(allowed)) }
        if !denied.isEmpty { parts.append("Turned off: " + names(denied) + ". Turn it on in System Settings > Privacy & Security > Automation > CleanAnalog") }
        if !undecided.isEmpty { parts.append("Not asked yet: " + names(undecided)) }
        let closed = browsers.filter { $0.access == .notRunning }
        if running.isEmpty {
            parts.append("Open a browser to check or allow it. macOS asks the first time the Browsers screen reads its tabs")
        } else if !closed.isEmpty {
            parts.append("Not running, so not checked: " + names(closed))
        }
        return "Lets the Browsers screen list and close tabs. " + parts.joined(separator: ". ") + "."
    }

    private var automationAction: (String, () -> Void)? {
        if asking { return nil }
        if !denied.isEmpty { return ("Open Settings…", { SystemSettings.open(.automation) }) }
        if !undecided.isEmpty { return ("Allow…", { Task { await askUndecided() } }) }
        return nil
    }

    private func names(_ list: [BrowserAccess]) -> String {
        ListFormatter.localizedString(byJoining: list.map(\.name))
    }

    /// Reads the current decisions without showing any prompt.
    private func refresh() async {
        let automation = app.env.browsers
        let candidates = BrowserDefinition.all.filter { TabScripting.of($0) != nil && automation.appPath(bundleID: $0.bundleID) != nil }
        browsers = await Task.detached(priority: .userInitiated) {
            candidates.map { BrowserAccess(name: $0.name, bundleID: $0.bundleID, access: automation.access(bundleID: $0.bundleID, ask: false)) }
        }.value
    }

    /// Shows the macOS "CleanAnalog wants to control …" prompt for each running browser that
    /// has not been asked. The call blocks until the user answers, so it runs off the main thread.
    private func askUndecided() async {
        asking = true
        let automation = app.env.browsers
        let targets = undecided.map(\.bundleID)
        await Task.detached(priority: .userInitiated) {
            for bundleID in targets { _ = automation.access(bundleID: bundleID, ask: true) }
        }.value
        asking = false
        await refresh()
    }

    // MARK: Row

    enum RowState {
        case granted, denied, notAsked, working, perTask, notNeeded

        var symbol: String {
            switch self {
            case .granted: Symbol.checkCircleFill
            case .denied: "xmark.circle.fill"
            case .notAsked, .working: "circle.dotted"
            case .perTask: "key.fill"
            case .notNeeded: "minus.circle"
            }
        }

        var color: Color {
            switch self {
            case .granted: Palette.riskSafe
            case .denied: Palette.riskReview
            default: Palette.textTertiary
            }
        }

        var label: String {
            switch self {
            case .granted: "Allowed"
            case .denied: "Off"
            case .notAsked: "Not asked"
            case .working: "Waiting for you…"
            case .perTask: "Asked per task"
            case .notNeeded: "Not needed"
            }
        }
    }

    private func row(_ title: String, state: RowState, detail: String, action: (String, () -> Void)?) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: state.symbol).foregroundStyle(state.color).frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(Typo.body)
                Text(detail).font(Typo.caption).foregroundStyle(Palette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if let action {
                Button(action.0, action: action.1).buttonStyle(CAButtonStyle(.secondary, size: .small))
            } else {
                Text(state.label).font(Typo.caption).foregroundStyle(state == .granted ? Palette.riskSafe : Palette.textTertiary)
            }
        }
        .padding(.vertical, 8)
    }
}

private extension PermissionStatus {
    var rowState: PermissionSettingsRows.RowState {
        switch self {
        case .granted: .granted
        case .denied: .denied
        case .unknown: .notAsked
        }
    }
}
