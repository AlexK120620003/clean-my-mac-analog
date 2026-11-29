import CleanCoreKit
import CleanMacKit
import CleanUI
import SwiftUI

/// WP11 rows for Settings: launch at login, the weekly safe cleanup and notification choices.
/// Kept apart from SettingsView so parallel work packages touch fewer shared lines.

struct LaunchAtLoginRow: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let schedule = app.schedule
        ToggleRow("Launch at login", detail: loginDetail(schedule.loginStatus), symbol: "power",
                  isOn: Binding(get: { schedule.launchAtLogin }, set: { schedule.setLaunchAtLogin($0) }))
            .disabled(schedule.loginStatus == .unavailable)
            .onAppear { schedule.reload() }
    }

    private func loginDetail(_ status: BackgroundServiceStatus) -> String {
        switch status {
        case .needsApproval: "Allow CleanAnalog in System Settings > General > Login Items"
        case .unavailable: "Available in the app bundle built by scripts/build-app.sh"
        case .on, .off: "Starts in the menu bar, without opening a window"
        }
    }
}

struct ScheduleSettingsRows: View {
    @Environment(AppModel.self) private var app

    private static let hours: [(Int, String)] = (0..<24).map { ($0, String(format: "%02d:00", $0)) }
    private static let weekdays: [(Int, String)] = {
        let names = Calendar.current.weekdaySymbols
        // Monday first, Sunday last.
        return [2, 3, 4, 5, 6, 7, 1].map { ($0, names[$0 - 1]) }
    }()

    var body: some View {
        let model = app.schedule
        VStack(alignment: .leading, spacing: 0) {
            ToggleRow("Scheduled safe cleanup",
                      detail: "Removes only the junk Smart Scan marks Safe. Follows Dry run, the Trash preference and Exclusions.",
                      symbol: "calendar",
                      isOn: Binding(get: { model.isEnabled }, set: { model.setEnabled($0) }))
                .disabled(model.agentStatus == .unavailable && !model.isEnabled)
            if model.isEnabled {
                HStack(spacing: 8) {
                    Image(systemName: "clock").foregroundStyle(Palette.textSecondary).frame(width: 20)
                    Text("When").font(Typo.body)
                    Spacer()
                    FilterMenu("", options: CleanupSchedule.Frequency.allCases.map { ($0, $0.title) },
                               selection: Binding(get: { model.schedule.frequency }, set: { v in model.update { $0.frequency = v } }))
                    if model.schedule.frequency == .weekly {
                        FilterMenu("", options: Self.weekdays,
                                   selection: Binding(get: { model.schedule.weekday }, set: { v in model.update { $0.weekday = v } }))
                    }
                    FilterMenu("", options: Self.hours,
                               selection: Binding(get: { model.schedule.hour }, set: { v in model.update { $0.hour = v } }))
                }
                .padding(.vertical, 8)
            }
            HStack(spacing: 10) {
                Image(systemName: "info.circle").foregroundStyle(Palette.textTertiary).frame(width: 20)
                Text(model.error ?? model.statusText).font(Typo.caption)
                    .foregroundStyle(model.error == nil ? Palette.textTertiary : Palette.riskCaution)
                Spacer()
                if model.agentStatus == .needsApproval {
                    Button("Open Login Items…") { BackgroundServices.openLoginItemsSettings() }
                        .buttonStyle(CAButtonStyle(.secondary, size: .small))
                }
            }
            .padding(.vertical, 8)
        }
        .onAppear { model.reload() }
    }
}

struct NotificationSettingsRows: View {
    @Environment(AppModel.self) private var app
    @State private var authorized: Bool?

    var body: some View {
        @Bindable var health = app.health
        VStack(alignment: .leading, spacing: 0) {
            ToggleRow("Alerts as notifications", detail: authorizationDetail, symbol: "bell", isOn: $health.notificationsOn)
            if health.notificationsOn {
                ForEach(HealthAlertKind.allCases, id: \.self) { kind in
                    ToggleRow(kind.title, symbol: kind.symbol,
                              isOn: Binding(get: { health.isEnabled(kind) }, set: { health.setEnabled(kind, $0) }))
                        .padding(.leading, 20)
                }
            }
        }
        .task { authorized = await SystemNotifications.isAuthorized() }
    }

    private var authorizationDetail: String {
        if authorized == false, SystemNotifications.isAvailable {
            return "Notifications are off for CleanAnalog in System Settings > Notifications. Alerts still show in the menu bar."
        }
        return "Each alert is sent once, again only if it gets worse or after a quiet period. Always listed in the menu bar."
    }
}
