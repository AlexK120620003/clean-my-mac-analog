import Foundation
import Testing
@testable import CleanCoreKit

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let esc = ScreenCleaningSession.escapeKeyCode
private let letterA: UInt16 = 0

@Suite("Screen Cleaning session")
struct ScreenCleaningSessionTests {
    @Test func endsWhenTheTimerRunsOut() {
        var session = ScreenCleaningSession(startedAt: t0, duration: 60)
        #expect(session.tick(at: t0.addingTimeInterval(59.9)) == nil)
        #expect(session.remaining(at: t0.addingTimeInterval(59.9)) > 0)
        #expect(session.tick(at: t0.addingTimeInterval(60)) == .timer)
        #expect(session.remaining(at: t0.addingTimeInterval(90)) == 0)
    }

    @Test func holdingCommandEscapeEndsAfterTheHoldTime() {
        var session = ScreenCleaningSession(startedAt: t0, duration: 60, holdToExit: 2)
        session.modifiersChanged(command: true, at: t0.addingTimeInterval(5))
        session.keyDown(keyCode: esc, command: true, at: t0.addingTimeInterval(5))
        #expect(session.isHoldingExitChord)
        #expect(session.tick(at: t0.addingTimeInterval(6)) == nil)
        #expect(session.exitProgress(at: t0.addingTimeInterval(6)) == 0.5)
        // Key repeat while held must not restart the hold.
        session.keyDown(keyCode: esc, command: true, at: t0.addingTimeInterval(6.5))
        #expect(session.tick(at: t0.addingTimeInterval(7)) == .exitChord)
        #expect(session.exitProgress(at: t0.addingTimeInterval(7)) == 1)
    }

    @Test func releasingEitherKeyResetsTheHold() {
        var session = ScreenCleaningSession(startedAt: t0, duration: 60, holdToExit: 2)
        session.keyDown(keyCode: esc, command: true, at: t0.addingTimeInterval(1))
        session.modifiersChanged(command: false, at: t0.addingTimeInterval(2.5))
        #expect(!session.isHoldingExitChord)
        #expect(session.tick(at: t0.addingTimeInterval(3.5)) == nil)
        session.modifiersChanged(command: true, at: t0.addingTimeInterval(4))
        #expect(session.tick(at: t0.addingTimeInterval(5.9)) == nil)
        session.keyUp(keyCode: esc, command: true, at: t0.addingTimeInterval(5.95))
        #expect(session.tick(at: t0.addingTimeInterval(7)) == nil)
    }

    @Test func escapeAloneOrOtherKeysDoNotExit() {
        var session = ScreenCleaningSession(startedAt: t0, duration: 60)
        session.keyDown(keyCode: esc, command: false, at: t0)
        #expect(!session.isHoldingExitChord)
        session.keyUp(keyCode: esc, command: false, at: t0.addingTimeInterval(0.5))
        session.keyDown(keyCode: letterA, command: true, at: t0.addingTimeInterval(1))
        #expect(session.tick(at: t0.addingTimeInterval(10)) == nil)
        #expect(session.exitProgress(at: t0.addingTimeInterval(10)) == 0)
    }

    @Test func firstEndReasonWins() {
        var session = ScreenCleaningSession(startedAt: t0, duration: 60)
        session.end(.inputLockLost)
        session.end(.finishButton)
        #expect(session.tick(at: t0.addingTimeInterval(120)) == .inputLockLost)
        // Input after the end changes nothing.
        session.keyDown(keyCode: esc, command: true, at: t0.addingTimeInterval(121))
        #expect(!session.isHoldingExitChord)
    }

    @Test func countdownText() {
        #expect(ScreenCleaningSession.countdownText(60) == "1:00")
        #expect(ScreenCleaningSession.countdownText(59.2) == "1:00")
        #expect(ScreenCleaningSession.countdownText(9) == "0:09")
        #expect(ScreenCleaningSession.countdownText(0) == "0:00")
    }

    @Test func durationsAreCappedAtFiveMinutes() {
        #expect(ScreenCleaningDuration.allCases.map(\.seconds).max() == 300)
        #expect(ScreenCleaningDuration.halfMinute.title == "30 sec")
        #expect(ScreenCleaningDuration.twoMinutes.title == "2 min")
    }
}
