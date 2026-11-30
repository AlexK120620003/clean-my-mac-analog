import Foundation

/// How long a Screen Cleaning session lasts before the overlay closes by itself.
/// Capped at five minutes on purpose: the timer is the exit that always works.
public enum ScreenCleaningDuration: Int, CaseIterable, Sendable, Identifiable, Codable {
    case halfMinute = 30
    case oneMinute = 60
    case twoMinutes = 120
    case fiveMinutes = 300

    public static let `default`: ScreenCleaningDuration = .oneMinute

    public var id: Int { rawValue }
    public var seconds: TimeInterval { TimeInterval(rawValue) }
    public var title: String { rawValue < 60 ? "\(rawValue) sec" : "\(rawValue / 60) min" }
}

/// Pure state of one Screen Cleaning session: the countdown and the hold-to-exit chord
/// (Command + Escape held together). Fed with key events and clock ticks, no AppKit,
/// so the exit rules are unit tested on Linux.
public struct ScreenCleaningSession: Sendable, Equatable {
    public enum EndReason: Sendable, Equatable {
        /// The countdown reached zero.
        case timer
        /// Command + Escape were held for `holdToExit` seconds.
        case exitChord
        /// The Finish button on the overlay (only shown while the pointer is not locked).
        case finishButton
        /// macOS switched the input lock off (event tap disabled), so the overlay closes too.
        case inputLockLost
        /// Displays changed, the Mac is going to sleep, or the app is quitting.
        case systemEvent
    }

    /// Virtual key code of Escape on every Mac keyboard layout (kVK_Escape).
    public static let escapeKeyCode: UInt16 = 53
    public static let defaultHoldToExit: TimeInterval = 2

    public let startedAt: Date
    public let duration: TimeInterval
    public let holdToExit: TimeInterval
    public private(set) var endReason: EndReason?

    private var escapeDown = false
    private var commandDown = false
    private var chordStartedAt: Date?

    public init(startedAt: Date, duration: TimeInterval, holdToExit: TimeInterval = ScreenCleaningSession.defaultHoldToExit) {
        self.startedAt = startedAt
        self.duration = max(1, duration)
        self.holdToExit = max(0.1, holdToExit)
    }

    public var isFinished: Bool { endReason != nil }

    /// True while both keys of the exit chord are down.
    public var isHoldingExitChord: Bool { chordStartedAt != nil }

    // MARK: Input

    /// A key went down. Key repeat sends this again while the key is held; that is harmless.
    public mutating func keyDown(keyCode: UInt16, command: Bool, at time: Date) {
        if keyCode == Self.escapeKeyCode { escapeDown = true }
        commandDown = command
        updateChord(at: time)
    }

    public mutating func keyUp(keyCode: UInt16, command: Bool, at time: Date) {
        if keyCode == Self.escapeKeyCode { escapeDown = false }
        commandDown = command
        updateChord(at: time)
    }

    /// Modifier keys changed (Command pressed or released).
    public mutating func modifiersChanged(command: Bool, at time: Date) {
        commandDown = command
        updateChord(at: time)
    }

    private mutating func updateChord(at time: Date) {
        guard !isFinished else { return }
        if escapeDown && commandDown {
            if chordStartedAt == nil { chordStartedAt = time }
        } else {
            chordStartedAt = nil
        }
        _ = tick(at: time)
    }

    // MARK: Clock

    /// Advances the session. Returns the end reason once the session is over.
    @discardableResult
    public mutating func tick(at time: Date) -> EndReason? {
        if let endReason { return endReason }
        if let start = chordStartedAt, time.timeIntervalSince(start) >= holdToExit {
            endReason = .exitChord
        } else if time.timeIntervalSince(startedAt) >= duration {
            endReason = .timer
        }
        return endReason
    }

    /// Ends the session for a reason outside the key chord and the timer. The first reason wins.
    public mutating func end(_ reason: EndReason) {
        if endReason == nil { endReason = reason }
    }

    /// Seconds left on the countdown, never negative.
    public func remaining(at time: Date) -> TimeInterval {
        max(0, duration - time.timeIntervalSince(startedAt))
    }

    /// 0...1 progress of the hold-to-exit chord, for the ring on the overlay.
    public func exitProgress(at time: Date) -> Double {
        guard let start = chordStartedAt else { return endReason == .exitChord ? 1 : 0 }
        return min(1, max(0, time.timeIntervalSince(start) / holdToExit))
    }

    /// "0:42" style countdown text.
    public static func countdownText(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds.rounded(.up))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}
