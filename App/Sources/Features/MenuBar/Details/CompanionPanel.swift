import AppKit
import CleanUI
import SwiftUI

/// Shows a detail panel as a separate borderless window to the left of the menu bar popover,
/// top-aligned, same height, 8 pt gap.
///
/// The panel never becomes key: the popover closes as soon as it loses key status, so clicks in
/// the panel must leave the popover key. Buttons still work because the hosting view accepts the
/// first mouse click.
@MainActor
final class CompanionPanelController {
    private var window: CompanionWindow?

    /// Positions and shows the panel. Returns false when there is no room on the left of the
    /// popover (or the popover window is unknown); the caller then shows the panel in place.
    func show(model: MenuBarDetailModel, app: AppModel, next popover: NSWindow?) -> Bool {
        guard let popover, let screen = popover.screen ?? NSScreen.main else { return false }
        let size = Metrics.detailPanel
        let frame = NSRect(
            x: popover.frame.minX - Metrics.detailPanelGap - size.width,
            y: popover.frame.maxY - size.height,
            width: size.width,
            height: size.height
        )
        guard frame.minX >= screen.visibleFrame.minX else { return false }

        let window = self.window ?? makeWindow(model: model, app: app)
        self.window = window
        window.level = popover.level
        window.appearance = popover.effectiveAppearance

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        window.setFrame(reduceMotion ? frame : frame.offsetBy(dx: 8, dy: 0), display: false)
        window.alphaValue = 0
        window.orderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().setFrame(frame, display: true)
            window.animator().alphaValue = 1
        }
        return true
    }

    func hide() {
        window?.orderOut(nil)
    }

    private func makeWindow(model: MenuBarDetailModel, app: AppModel) -> CompanionWindow {
        let window = CompanionWindow(contentRect: NSRect(origin: .zero, size: Metrics.detailPanel))
        let root = DetailPanelView(back: nil)
            .environment(app)
            .environment(model)
            .preferredColorScheme(app.settings.theme.colorScheme)
        let host = FirstMouseHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: Metrics.detailPanel)
        host.autoresizingMask = [.width, .height]
        window.contentView = host
        return window
    }
}

/// Borderless, non-activating panel that can never become key or main.
final class CompanionWindow: NSPanel {
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Lets the first click on a button in the non-key panel act right away.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Reports the NSWindow that hosts a SwiftUI view (the MenuBarExtra window).
struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = ReaderView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class ReaderView: NSView {
        var onWindow: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindow?(window)
        }
    }
}
