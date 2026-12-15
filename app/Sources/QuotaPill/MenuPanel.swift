import AppKit
import SwiftUI

/// The panel under the menu bar item: a borderless, non-activating panel that
/// can still take keyboard focus. The SwiftUI content paints an opaque token
/// background; the window itself is clear only outside the rounded corners.
final class MenuPanel: NSPanel {
    var onCancel: (() -> Void)?

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: 200),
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
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Esc, and VoiceOver's escape (dismiss) gesture, which sends the same action.
    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

@MainActor
final class MenuPanelController: NSObject, NSWindowDelegate {
    let model = PanelModel()
    private let panel = MenuPanel()
    private weak var button: NSStatusBarButton?
    private var outsideClickMonitor: Any?
    private var closedAt = Date.distantPast

    var isOpen: Bool { panel.isVisible }

    init(store: QuotaStore) {
        super.init()
        let host = NSHostingView(rootView: PanelView(store: store, model: model) { [weak self] size in
            self?.resize(to: size)
        })
        host.sizingOptions = []
        panel.contentView = host
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.close(returnFocus: true) }
    }

    func toggle(below button: NSStatusBarButton) {
        if isOpen {
            close(returnFocus: true)
        } else if Date().timeIntervalSince(closedAt) > 0.3 {
            // A click on the item first resigns the panel's key status; do not reopen it at once.
            open(below: button)
        }
    }

    func open(below button: NSStatusBarButton) {
        self.button = button
        if let host = panel.contentView {
            host.layoutSubtreeIfNeeded()
            place(size: host.fittingSize)
        }
        panel.makeKeyAndOrderFront(nil)
        button.highlight(true)
        model.openCount += 1
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.close(returnFocus: false) }
        }
    }

    func close(returnFocus: Bool) {
        guard isOpen else { return }
        panel.orderOut(nil)
        closedAt = Date()
        button?.highlight(false)
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
        if returnFocus, let button {
            // Return keyboard and VoiceOver focus to the menu bar item.
            button.window?.makeFirstResponder(button)
            NSAccessibility.post(element: button, notification: .layoutChanged, userInfo: [.uiElements: [button]])
            NSAccessibility.post(element: button, notification: .focusedUIElementChanged)
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        close(returnFocus: false)
    }

    private func resize(to size: CGSize) {
        guard isOpen else { return }
        place(size: size)
    }

    /// Under the item, centred on it, kept inside the screen, top edge fixed.
    private func place(size: CGSize) {
        guard let buttonWindow = button?.window, size.width > 0, size.height > 0 else { return }
        let anchor = buttonWindow.frame
        let screen = (buttonWindow.screen ?? NSScreen.main)?.visibleFrame ?? anchor
        var x = anchor.midX - size.width / 2
        x = min(max(x, screen.minX + 8), screen.maxX - size.width - 8)
        let top = anchor.minY - 4
        panel.setFrame(NSRect(x: x, y: top - size.height, width: size.width, height: size.height), display: true)
    }
}
