import CleanCoreKit
import CleanMacKit
import CleanUI
import SwiftUI

/// Tools > Screen Cleaning: start screen, options and the Accessibility state.
struct ScreenCleaningView: View {
    @Environment(AppModel.self) private var app

    private var model: ScreenCleaningModel { app.screenCleaning }

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader("Screen Cleaning", subtitle: "Black out every display and lock the keyboard and trackpad while you wipe them.")
            ScrollView {
                VStack(alignment: .leading, spacing: Space.l) {
                    if !model.accessibilityGranted {
                        PermissionCallout(
                            title: "Accessibility is off.",
                            message: "CleanAnalog needs it to hold back key presses and trackpad clicks while you clean.",
                            action: model.requestPermission
                        )
                    }
                    HStack(alignment: .top, spacing: Space.l) {
                        howItWorks.frame(maxWidth: .infinity)
                        options(model: model).frame(width: 340)
                    }
                    InfoCallout("The power button, Touch ID and Force Quit (Option + Command + Escape) keep working. "
                        + "If macOS switches the lock off or CleanAnalog stops responding, the screen comes back on its own.",
                        symbol: "lifepreserver")
                }
                .padding(.horizontal, Space.gutter)
                .padding(.bottom, Space.gutter)
            }
        }
        .onAppear { model.refreshPermission() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshPermission()
        }
    }

    private var howItWorks: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(spacing: 10) {
                IconTile("display")
                Text("How it works").font(Typo.headline)
            }
            step(1, "Every display turns black, so dust and smudges are easy to spot.")
            step(2, model.lockPointer
                 ? "Keys, the trackpad and the mouse do nothing until the session ends."
                 : "Keys do nothing until the session ends. The pointer still works for the Finish button.")
            step(3, "Hold Command and Escape together for 2 seconds to finish early.")
            step(4, "Otherwise the screen comes back by itself after \(model.duration.title).")
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Palette.surfaceCard, in: RoundedRectangle(cornerRadius: Radius.card))
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(Typo.caption2.monospacedDigit())
                .foregroundStyle(Palette.accentText)
                .frame(width: 20, height: 20)
                .background(Palette.accentSoft, in: Circle())
            Text(text).font(Typo.body).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func options(model: ScreenCleaningModel) -> some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: Space.s) {
            Text("Session").font(Typo.headline)
            VStack(alignment: .leading, spacing: 6) {
                Text("Ends by itself after").font(Typo.caption).foregroundStyle(Palette.textTertiary)
                SegmentedPill(ScreenCleaningDuration.allCases.map { ($0, $0.title, String?.none) }, selection: $model.duration)
            }
            ToggleRow("Lock the trackpad and mouse too",
                      detail: "Off: the pointer stays free so you can click Finish.",
                      isOn: $model.lockPointer)
            Divider().overlay(Palette.separator)
            Button { model.start() } label: {
                Label("Start cleaning", systemImage: "sparkles")
            }
            .buttonStyle(CAButtonStyle(.primaryFilled, size: .large, fullWidth: true))
            .disabled(!model.accessibilityGranted)
            if !model.accessibilityGranted {
                Button("Start with the screen only") { model.start(screenOnly: true) }
                    .buttonStyle(CAButtonStyle(.secondary, fullWidth: true))
                Text("Without Accessibility only CleanAnalog catches the keys. Spotlight, media keys and trackpad gestures still work.")
                    .font(Typo.caption)
                    .foregroundStyle(Palette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = model.startError {
                Text(error).font(Typo.caption).foregroundStyle(Palette.riskCaution)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let note = model.lastEndNote {
                Text(note).font(Typo.caption).foregroundStyle(Palette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Space.m)
        .background(Palette.surfaceCard, in: RoundedRectangle(cornerRadius: Radius.card))
    }
}

/// Content of the black overlay. The primary display shows the countdown and how to leave;
/// the others stay plain black.
struct CleaningOverlayView: View {
    @Environment(ScreenCleaningModel.self) private var model
    let isPrimary: Bool

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if isPrimary, let session = model.session {
                content(session)
            }
        }
        .preferredColorScheme(.dark)
    }

    private func content(_ session: ScreenCleaningSession) -> some View {
        let remaining = session.remaining(at: model.now)
        let exit = session.exitProgress(at: model.now)
        return VStack(spacing: 22) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.08), lineWidth: 6)
                Circle()
                    .trim(from: 0, to: remaining / session.duration)
                    .stroke(Color.white.opacity(0.22), style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                if exit > 0 {
                    Circle()
                        .trim(from: 0, to: exit)
                        .stroke(Palette.accent, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                Text(ScreenCleaningSession.countdownText(remaining))
                    .font(.system(size: 34, weight: .light).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.7))
            }
            .frame(width: 150, height: 150)

            VStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.6))
                Text(session.isHoldingExitChord ? "Keep holding…" : "Hold ⌘ Command and Esc for 2 seconds to finish")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.white.opacity(session.isHoldingExitChord ? 0.75 : 0.4))
            }
            if model.showsFinishButton {
                Button("Finish") { model.finish(.finishButton) }
                    .buttonStyle(CAButtonStyle(.secondary))
            }
        }
    }

    private var title: String {
        switch model.mode {
        case .fullLock: model.lockPointer ? "Keyboard and trackpad are locked" : "Keyboard is locked"
        case .screenOnly: "Screen off for cleaning"
        }
    }
}
