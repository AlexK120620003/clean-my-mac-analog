import AppKit
import CleanCoreKit
import CleanMacKit
import Observation
import SwiftUI

/// Screen Cleaning: black out every display and hold back keyboard and trackpad input
/// while the user wipes them. Three exits always work: the timer (5 minutes at most),
/// holding Command + Escape, and macOS itself (quitting the app or a disabled tap lifts the lock).
@MainActor
@Observable
final class ScreenCleaningModel {
    enum Mode: Equatable {
        /// Event tap with Accessibility: keys (and optionally the pointer) are blocked system-wide.
        case fullLock
        /// No Accessibility: the overlay catches keys sent to CleanAnalog, system shortcuts still work.
        case screenOnly
    }

    private let defaults = UserDefaults.standard

    var duration: ScreenCleaningDuration {
        didSet { defaults.set(duration.rawValue, forKey: "screenCleaning.duration") }
    }
    var lockPointer: Bool {
        didSet { defaults.set(lockPointer, forKey: "screenCleaning.lockPointer") }
    }

    private(set) var accessibilityGranted = AccessibilityPermission.isGranted
    private(set) var session: ScreenCleaningSession?
    private(set) var mode: Mode = .fullLock
    /// Clock of the running session, updated ten times a second for the overlay.
    private(set) var now = Date()
    private(set) var lastEnd: ScreenCleaningSession.EndReason?
    var startError: String?

    var isRunning: Bool { session != nil }
    /// The overlay shows a Finish button whenever the pointer still works.
    var showsFinishButton: Bool { mode == .screenOnly || !lockPointer }

    @ObservationIgnored private var inputLock: InputLock?
    @ObservationIgnored private var localMonitor: Any?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private var savedPresentation: NSApplication.PresentationOptions = []
    private let overlay = CleaningOverlayController()
    private let displaySleep = DisplaySleepBlocker()
    private let watchdog = MainThreadWatchdog()

    init() {
        duration = ScreenCleaningDuration(rawValue: defaults.integer(forKey: "screenCleaning.duration")) ?? .default
        lockPointer = defaults.object(forKey: "screenCleaning.lockPointer") as? Bool ?? true
    }

    // MARK: Permission

    func refreshPermission() {
        accessibilityGranted = AccessibilityPermission.isGranted
        if accessibilityGranted { startError = nil }
    }

    func requestPermission() {
        AccessibilityPermission.request()
        AccessibilityPermission.openSettings()
    }

    // MARK: Session

    func start(screenOnly: Bool = false) {
        guard session == nil else { return }
        refreshPermission()
        startError = nil
        if screenOnly {
            mode = .screenOnly
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
                let type = event.type
                let keyCode = event.keyCode
                let command = event.modifierFlags.contains(.command)
                MainActor.assumeIsolated { self?.handleLocal(type: type, keyCode: keyCode, command: command) }
                return nil
            }
        } else {
            guard accessibilityGranted else {
                startError = "Turn on CleanAnalog in Accessibility first, or start with the screen only."
                return
            }
            let lock = InputLock { [weak self] event in self?.handle(event) }
            guard lock.start(blockPointer: lockPointer) else {
                startError = "macOS did not allow the input lock. Check that CleanAnalog is on in Privacy & Security > Accessibility."
                return
            }
            mode = .fullLock
            inputLock = lock
        }

        let started = Date()
        now = started
        lastEnd = nil
        session = ScreenCleaningSession(startedAt: started, duration: duration.seconds)

        NSApp.activate(ignoringOtherApps: true)
        savedPresentation = NSApp.presentationOptions
        // Force Quit stays enabled on purpose: the user can always get out.
        NSApp.presentationOptions = [.hideDock, .hideMenuBar, .disableProcessSwitching, .disableHideApplication, .disableAppleMenu]
        overlay.show(model: self)
        displaySleep.begin(reason: "CleanAnalog Screen Cleaning")
        watchdog.start()
        observeSystem()
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, var current = self.session else { return }
                let time = Date()
                self.now = time
                self.watchdog.beat()
                if let reason = current.tick(at: time) {
                    self.finish(reason)
                    return
                }
            }
        }
    }

    /// Ends the session and gives everything back. The input lock goes first.
    func finish(_ reason: ScreenCleaningSession.EndReason) {
        guard var current = session else { return }
        inputLock?.stop()
        inputLock = nil
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        localMonitor = nil
        current.end(reason)
        lastEnd = current.endReason
        session = nil
        ticker?.cancel()
        ticker = nil
        watchdog.stop()
        displaySleep.end()
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
        overlay.hide()
        NSApp.presentationOptions = savedPresentation
    }

    private func handle(_ event: InputLockEvent) {
        guard var current = session else { return }
        let time = Date()
        switch event {
        case let .keyDown(keyCode, command): current.keyDown(keyCode: keyCode, command: command, at: time)
        case let .keyUp(keyCode, command): current.keyUp(keyCode: keyCode, command: command, at: time)
        case let .modifiers(command): current.modifiersChanged(command: command, at: time)
        case .lockLost: current.end(.inputLockLost)
        }
        session = current
        if let reason = current.endReason { finish(reason) }
    }

    private func handleLocal(type: NSEvent.EventType, keyCode: UInt16, command: Bool) {
        switch type {
        case .keyDown: handle(.keyDown(keyCode: keyCode, command: command))
        case .keyUp: handle(.keyUp(keyCode: keyCode, command: command))
        default: handle(.modifiers(command: command))
        }
    }

    private func observeSystem() {
        let app = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        func on(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping @MainActor @Sendable (ScreenCleaningModel) -> Void) {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { action(self) } }
            }
            observers.append((center, token))
        }
        // Displays added or removed: cover the new set (hiding the Dock also posts this).
        on(app, NSApplication.didChangeScreenParametersNotification) { $0.overlay.show(model: $0) }
        on(app, NSApplication.willTerminateNotification) { $0.finish(.systemEvent) }
        on(workspace, NSWorkspace.willSleepNotification) { $0.finish(.systemEvent) }
        on(workspace, NSWorkspace.sessionDidResignActiveNotification) { $0.finish(.systemEvent) }
    }

    /// One line under the Start button about how the last session ended.
    var lastEndNote: String? {
        switch lastEnd {
        case .timer: "Last session ended when the timer ran out."
        case .exitChord: "Last session ended with Command + Escape."
        case .finishButton: "Last session ended with the Finish button."
        case .inputLockLost: "macOS switched the input lock off, so the last session ended early."
        case .systemEvent: "The last session ended because the Mac went to sleep, switched users or the app quit."
        case nil: nil
        }
    }
}

// MARK: - Overlay windows

/// Borderless black windows above everything, one per display.
@MainActor
final class CleaningOverlayController {
    private var windows: [NSWindow] = []

    func show(model: ScreenCleaningModel) {
        hide()
        let primary = NSScreen.main ?? NSScreen.screens.first
        for screen in NSScreen.screens {
            let window = OverlayWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false, screen: screen)
            window.setFrame(screen.frame, display: false)
            window.level = .screenSaver
            window.backgroundColor = .black
            window.isOpaque = true
            window.hasShadow = false
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            window.contentView = NSHostingView(rootView: CleaningOverlayView(isPrimary: screen == primary).environment(model))
            window.orderFrontRegardless()
            windows.append(window)
        }
        // Key window, so keys reach the local monitor in screen-only mode.
        windows.first(where: { $0.screen == primary })?.makeKeyAndOrderFront(nil)
    }

    func hide() {
        for window in windows { window.orderOut(nil) }
        windows.removeAll()
    }
}

private final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
