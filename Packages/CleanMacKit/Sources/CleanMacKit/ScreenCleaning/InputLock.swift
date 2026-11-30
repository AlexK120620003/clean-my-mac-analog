import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import IOKit.pwr_mgt

/// What the input lock saw. Key events carry the virtual key code and whether Command was down.
public enum InputLockEvent: Sendable, Equatable {
    case keyDown(keyCode: UInt16, command: Bool)
    case keyUp(keyCode: UInt16, command: Bool)
    case modifiers(command: Bool)
    /// macOS switched the event tap off (callback timeout or secure input). Input flows normally again.
    case lockLost
}

/// Accessibility permission (Privacy & Security > Accessibility). An event tap that can drop
/// events needs it; without it `CGEvent.tapCreate` returns nil.
public enum AccessibilityPermission {
    public static var isGranted: Bool { AXIsProcessTrusted() }

    /// Shows the system prompt once and adds CleanAnalog to the Accessibility list (switched off).
    public static func request() {
        // Literal value of kAXTrustedCheckOptionPrompt: the imported global is a mutable C var
        // that Swift 6 strict concurrency refuses to read.
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    public static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Swallows keyboard (and optionally trackpad and mouse) input system-wide with a CGEvent tap,
/// so the keyboard and trackpad can be wiped without typing or clicking anything.
///
/// Safety: the tap lives only inside this process. If the app quits or crashes, macOS removes it
/// and input comes back at once. If macOS disables the tap, `lockLost` is reported and the tap is
/// not re-enabled, so the caller ends the session instead of fighting the system.
@MainActor
public final class InputLock {
    public typealias Handler = @MainActor (InputLockEvent) -> Void

    private let handler: Handler
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var retained: Unmanaged<InputLock>?
    private var cursorDetached = false

    public init(handler: @escaping Handler) {
        self.handler = handler
    }

    public var isActive: Bool { tap != nil }

    /// Installs the tap. Returns false when macOS refuses it (no Accessibility permission).
    public func start(blockPointer: Bool) -> Bool {
        guard tap == nil else { return true }
        let mask = Self.keyboardMask | (blockPointer ? Self.pointerMask : 0)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        // The HID tap sees events before system shortcuts; the session tap is the fallback.
        guard let created = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                              eventsOfInterest: mask, callback: inputLockCallback, userInfo: refcon)
            ?? CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                 eventsOfInterest: mask, callback: inputLockCallback, userInfo: refcon)
        else { return false }
        guard let runLoopSource = CFMachPortCreateRunLoopSource(nil, created, 0) else {
            CFMachPortInvalidate(created)
            return false
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: created, enable: true)
        tap = created
        source = runLoopSource
        // The callback holds an unretained pointer, so keep self alive while the tap exists.
        retained = Unmanaged.passRetained(self)
        if blockPointer {
            // Freezes the cursor: trackpad movement no longer reaches hot corners or the Dock.
            CGAssociateMouseAndMouseCursorPosition(0)
            NSCursor.hide()
            cursorDetached = true
        }
        return true
    }

    /// Removes the tap and gives the cursor back. Safe to call more than once.
    public func stop() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        if cursorDetached {
            CGAssociateMouseAndMouseCursorPosition(1)
            NSCursor.unhide()
            cursorDetached = false
        }
        retained?.release()
        retained = nil
    }

    /// Runs on the main run loop for every tapped event. Returns true to drop the event.
    fileprivate func handle(rawType: UInt32, keyCode: UInt16, command: Bool) -> Bool {
        let event: InputLockEvent?
        let swallow: Bool
        switch rawType {
        case CGEventType.tapDisabledByTimeout.rawValue, CGEventType.tapDisabledByUserInput.rawValue:
            event = .lockLost
            swallow = false
        case CGEventType.keyDown.rawValue:
            event = .keyDown(keyCode: keyCode, command: command)
            swallow = true
        case CGEventType.keyUp.rawValue:
            event = .keyUp(keyCode: keyCode, command: command)
            swallow = true
        case CGEventType.flagsChanged.rawValue:
            event = .modifiers(command: command)
            swallow = true
        default:
            // Pointer, gesture and media key events: only types in the mask arrive here.
            event = nil
            swallow = true
        }
        if let event {
            // Delivered after the callback returns, so the handler may stop the tap safely.
            Task { @MainActor [weak self] in self?.handler(event) }
        }
        return swallow
    }

    private static func bit(_ type: UInt32) -> CGEventMask { CGEventMask(1) << CGEventMask(type) }

    /// Key down/up, modifier changes and NX_SYSDEFINED (14: media, brightness and volume keys).
    static let keyboardMask: CGEventMask =
        bit(CGEventType.keyDown.rawValue) | bit(CGEventType.keyUp.rawValue) | bit(CGEventType.flagsChanged.rawValue) | bit(14)

    /// Clicks, movement, scrolling and trackpad gestures (NSEvent types 18-20, 29-32, 34:
    /// rotate, begin/end gesture, gesture, magnify, swipe, smart magnify, pressure).
    static let pointerMask: CGEventMask = {
        let types: [CGEventType] = [
            .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .mouseMoved,
            .leftMouseDragged, .rightMouseDragged, .scrollWheel,
            .otherMouseDown, .otherMouseUp, .otherMouseDragged,
        ]
        let gestureTypes: [UInt32] = [18, 19, 20, 29, 30, 31, 32, 34]
        return types.reduce(CGEventMask(0)) { $0 | bit($1.rawValue) } | gestureTypes.reduce(CGEventMask(0)) { $0 | bit($1) }
    }()
}

/// C callback of the tap. The run loop source is on the main run loop, so this runs on the main thread.
private func inputLockCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                               refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let lock = Unmanaged<InputLock>.fromOpaque(refcon).takeUnretainedValue()
    let rawType = type.rawValue
    let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
    let command = event.flags.contains(.maskCommand)
    let swallow = MainActor.assumeIsolated { lock.handle(rawType: rawType, keyCode: keyCode, command: command) }
    return swallow ? nil : Unmanaged.passUnretained(event)
}

/// Keeps the display awake during a cleaning session, so it does not dim or sleep under the cloth.
@MainActor
public final class DisplaySleepBlocker {
    private var assertion: IOPMAssertionID = 0
    private var active = false

    public init() {}

    public func begin(reason: String) {
        guard !active else { return }
        // "PreventUserIdleDisplaySleep" is kIOPMAssertPreventUserIdleDisplaySleep.
        active = IOPMAssertionCreateWithName("PreventUserIdleDisplaySleep" as CFString,
                                             IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                             reason as CFString, &assertion) == kIOReturnSuccess
    }

    public func end() {
        guard active else { return }
        IOPMAssertionRelease(assertion)
        active = false
    }
}

/// Last line of defence for a session that locks the screen: if the main thread stops answering
/// (`beat()` not called for `limit` seconds), the app quits, and the overlay and the input lock
/// disappear with the process. A hung app must never leave the Mac covered and unusable.
public final class MainThreadWatchdog: @unchecked Sendable {
    private let lock = NSLock()
    private var lastBeat = Date()
    private var timer: DispatchSourceTimer?
    private let limit: TimeInterval

    public init(limit: TimeInterval = 10) {
        self.limit = limit
    }

    public func start() {
        beat()
        let source = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        source.schedule(deadline: .now() + 1, repeating: 1)
        source.setEventHandler { [weak self] in self?.check() }
        lock.withLock { timer?.cancel(); timer = source }
        source.resume()
    }

    public func beat() {
        lock.withLock { lastBeat = Date() }
    }

    public func stop() {
        lock.withLock {
            timer?.cancel()
            timer = nil
        }
    }

    private func check() {
        let stale = lock.withLock { timer == nil ? 0 : Date().timeIntervalSince(lastBeat) }
        if stale > limit {
            NSLog("CleanAnalog: main thread unresponsive for %.0f s during Screen Cleaning, quitting to release the screen.", stale)
            exit(EXIT_FAILURE)
        }
    }
}
