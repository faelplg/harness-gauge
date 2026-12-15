import AppKit
import SwiftUI

private let initialPanelSize = CGSize(width: panelWidth, height: 200)

/// Centers the panel below the status item in screen coordinates.
func menuPanelFrame(anchor: CGRect, visibleFrame: CGRect, size: CGSize) -> CGRect {
    let size = size.width > 0 && size.height > 0 ? size : initialPanelSize
    let x = min(max(anchor.midX - size.width / 2, visibleFrame.minX + 8),
                visibleFrame.maxX - size.width - 8)
    let top = anchor.minY - 4
    return CGRect(x: x, y: top - size.height, width: size.width, height: size.height)
}

/// The panel under the menu bar item: a borderless, non-activating panel that
/// can still take keyboard focus. The SwiftUI content paints an opaque token
/// background; the window itself is clear only outside the rounded corners.
class MenuPanel: NSPanel {
    var onCancel: (() -> Void)?
    /// Sees each key press before the content; returns true to consume it.
    var onKeyDown: ((NSEvent) -> Bool)?

    init() {
        super.init(
            contentRect: NSRect(origin: .zero, size: initialPanelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        // Reduce Motion or not, the panel appears and disappears without animation.
        animationBehavior = .none
        setAccessibilityLabel("Harness Gauge")
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKeyDown?(event) == true { return }
        forward(event)
    }

    /// Hands an event on to AppKit's normal dispatch. Separate so tests can
    /// see which events got past `onKeyDown`.
    func forward(_ event: NSEvent) {
        super.sendEvent(event)
    }

    /// Esc, and the keyboard's cancel action.
    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    /// VoiceOver's dismiss (escape) gesture and other assistive cancel actions.
    override func accessibilityPerformCancel() -> Bool {
        onCancel?()
        return true
    }
}

@MainActor
final class MenuPanelController: NSObject, NSWindowDelegate {
    let model = PanelModel()
    private let panel: MenuPanel
    private weak var button: NSStatusBarButton?
    private var measuredSize = CGSize.zero
    private var outsideClickMonitor: Any?
    /// Called after the panel opens or closes, so the item redraws pressed or at rest.
    var onOpenChange: (() -> Void)?

    var isOpen: Bool { panel.isVisible }

    init(store: QuotaStore, panel: MenuPanel = MenuPanel()) {
        self.panel = panel
        super.init()
        let host = NSHostingView(rootView: PanelView(store: store, model: model) { [weak self] size in
            self?.resize(to: size)
        })
        host.sizingOptions = []
        panel.contentView = host
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.close(returnFocus: true) }
        panel.onKeyDown = { [weak self] event in
            self?.revealFocusRing(keyCode: event.keyCode, modifierFlags: event.modifierFlags) ?? false
        }
    }

    /// A click, keyboard or VoiceOver press on the item: open when closed, close when open.
    func toggle(below button: NSStatusBarButton, origin: PanelOpenOrigin) {
        if isOpen {
            close(returnFocus: true)
        } else {
            open(below: button, origin: origin)
        }
    }

    /// Shows the ring on the first Tab or arrow key after a pointer open. That
    /// key is consumed: focus is already on the first row, so it only reveals it.
    private func revealFocusRing(keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags) -> Bool {
        guard isOpen, !model.showsFocusRing,
              isFocusNavigationKey(keyCode: keyCode, modifierFlags: modifierFlags) else { return false }
        model.showsFocusRing = true
        return true
    }

    func open(below button: NSStatusBarButton, origin: PanelOpenOrigin) {
        guard !isOpen else { return }
        self.button = button
        // Set before the first layout and paint, so a click after a keyboard
        // open never shows one frame with the ring. After a click the ring
        // stays hidden until Tab or an arrow key (AC-G14), but the panel is
        // key, so Esc still closes it.
        model.showsFocusRing = origin.showsFocusRingOnOpen
        panel.contentView?.layoutSubtreeIfNeeded()
        guard place() else { return }
        panel.makeKeyAndOrderFront(nil)
        button.highlight(true)
        onOpenChange?()
        // Moves keyboard focus to the first row; VoiceOver follows keyboard focus.
        model.openCount += 1
        if let host = panel.contentView {
            NSAccessibility.post(element: panel, notification: .focusedWindowChanged)
            NSAccessibility.post(element: host, notification: .layoutChanged, userInfo: [.uiElements: [host]])
        }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.close(returnFocus: false) }
        }
    }

    func close(returnFocus: Bool) {
        removeMonitor()
        guard isOpen else { return }
        panel.orderOut(nil)
        button?.highlight(false)
        onOpenChange?()
        if returnFocus, let button {
            giveFocusBack(to: button)
        }
    }

    /// Stops watching clicks and hides the panel. Called when the app quits.
    func teardown() {
        close(returnFocus: false)
        panel.delegate = nil
        panel.onCancel = nil
        panel.onKeyDown = nil
        onOpenChange = nil
    }

    /// Gives keyboard and VoiceOver focus back to the menu bar item.
    private func giveFocusBack(to button: NSStatusBarButton) {
        let tookFocus = button.window?.makeFirstResponder(button) ?? false
        if !tookFocus {
            // The status bar window may refuse first responder; VoiceOver still
            // moves to the element named in the layout change below.
            NSLog("Harness Gauge: the menu bar item did not take first responder; focus returned through accessibility only")
        }
        NSAccessibility.post(element: button, notification: .layoutChanged, userInfo: [.uiElements: [button]])
        NSAccessibility.post(element: button, notification: .focusedUIElementChanged)
    }

    private func removeMonitor() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    /// Losing key to another window closes the panel, except when the click is
    /// on the item itself: its action toggles the panel closed instead.
    func windowDidResignKey(_ notification: Notification) {
        if let event = NSApp.currentEvent, let itemWindow = button?.window, event.window === itemWindow { return }
        close(returnFocus: false)
    }

    func resize(to size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        // SwiftUI can report its size during layout, before the panel is visible.
        measuredSize = size
        if isOpen { place() }
    }

    @discardableResult
    private func place() -> Bool {
        guard let buttonWindow = button?.window,
              let screen = buttonWindow.screen ?? NSScreen.main else { return false }
        let frame = menuPanelFrame(anchor: buttonWindow.frame, visibleFrame: screen.visibleFrame, size: measuredSize)
        panel.setFrame(frame, display: true)
        return true
    }
}
