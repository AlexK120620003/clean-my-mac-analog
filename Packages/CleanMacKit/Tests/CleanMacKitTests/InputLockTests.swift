import CoreGraphics
@testable import CleanMacKit
import Testing

@Suite("InputLock masks")
@MainActor
struct InputLockTests {
    private func has(_ mask: CGEventMask, _ type: CGEventType) -> Bool {
        mask & (CGEventMask(1) << CGEventMask(type.rawValue)) != 0
    }

    @Test func keyboardMaskCoversKeysModifiersAndMediaKeys() {
        let mask = InputLock.keyboardMask
        #expect(has(mask, .keyDown))
        #expect(has(mask, .keyUp))
        #expect(has(mask, .flagsChanged))
        #expect(mask & (CGEventMask(1) << 14) != 0)
        #expect(!has(mask, .mouseMoved))
    }

    @Test func pointerMaskCoversClicksMovesScrollAndGestures() {
        let mask = InputLock.pointerMask
        for type: CGEventType in [.leftMouseDown, .leftMouseUp, .rightMouseDown, .mouseMoved, .leftMouseDragged, .scrollWheel, .otherMouseDown] {
            #expect(has(mask, type))
        }
        #expect(mask & (CGEventMask(1) << 29) != 0)
        #expect(!has(mask, .keyDown))
    }

    @Test func stopWithoutStartIsHarmless() {
        let lock = InputLock { _ in }
        lock.stop()
        #expect(!lock.isActive)
    }
}
