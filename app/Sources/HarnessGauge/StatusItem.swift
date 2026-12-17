import AppKit
import Observation
import SwiftUI

/// The menu bar item and its panel.
///
/// Why AppKit `NSStatusItem` + an opaque `NSPanel` instead of SwiftUI
/// `MenuBarExtra`: a MenuBarExtra label is flattened to a template image, so
/// the coloured state glyph would be lost; its `.window` style draws a system
/// material behind the content, which breaks the opaque panel (AC-G20); and it
/// exposes no hook for the item's accessibilityValue (AC-G15), returning focus
/// to the item on Esc (AC-G14) or following the item's effectiveAppearance
/// (AC-G16). To the user it looks and behaves like a MenuBarExtra.
@MainActor
final class StatusItemController: NSObject {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let store: QuotaStore
    private let panel: MenuPanelController
    private var appearanceObservation: NSKeyValueObservation?
    private var timer: Timer?
    private var contrastObserver: NSObjectProtocol?
    private var stopped = false
    #if DEBUG
    /// Set when something other than the store drives the item (the --measure check).
    var frozen = false
    #endif

    init(store: QuotaStore) {
        self.store = store
        panel = MenuPanelController(store: store)
        super.init()
        guard let button = item.button else { return }
        button.target = self
        button.action = #selector(clicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.imagePosition = .imageOnly
        // The image is drawn at its own size, never scaled to the button.
        button.imageScaling = .scaleNone
        button.setAccessibilityLabel(Bar.accessibilityLabel)
        panel.onOpenChange = { [weak self] in self?.render() }

        appearanceObservation = button.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in self?.render() }
        }
        contrastObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.render() }
        }
        // Ages move with the clock, so an idle reading turns old on screen.
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.render() }
        }
        observeStore()
    }

    /// Stops every timer, observer and monitor and removes the item. Called when the app quits.
    func stop() {
        stopped = true
        timer?.invalidate()
        timer = nil
        appearanceObservation?.invalidate()
        appearanceObservation = nil
        if let contrastObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(contrastObserver)
            self.contrastObserver = nil
        }
        panel.teardown()
        NSStatusBar.system.removeStatusItem(item)
    }

    var theme: Theme {
        Theme(
            appearance: item.button.map { Appearance($0.effectiveAppearance) } ?? .light,
            increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        )
    }

    private func observeStore() {
        guard !stopped else { return }
        withObservationTracking {
            render()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeStore() }
        }
    }

    func render() {
        guard !stopped else { return }
        #if DEBUG
        guard !frozen else { return }
        #endif
        let now = Date()
        show(Status.tools(
            reports: store.reports, now: now,
            failure: store.failure, lastAttempt: store.lastAttempt, lastReadings: store.lastReadings
        ), now: now)
    }

    /// Draws the item for the given statuses.
    ///
    /// The image is as tall as the real menu bar, and the item is exactly as
    /// wide as the image. With a variable length, NSStatusBarButton added its
    /// own 8 pt on each side (measured: 16 pt over the content on every
    /// fixture), so two "100%" segments took 161 pt against the ~145 pt budget
    /// (AC-G17). The design's 4 pt padding per side would still put that case
    /// at 153 pt, so the item has no padding: the content is the item.
    func show(_ tools: [ToolStatus], now: Date) {
        guard let button = item.button else { return }
        let theme = theme
        let scale = button.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let image = Self.apply(
            tools, now: now, theme: theme, highlighted: panel.isOpen,
            height: NSStatusBar.system.thickness, scale: scale, to: button
        )
        item.length = image.map { ceil($0.size.width) } ?? NSStatusItem.squareLength
        if panel.model.theme != theme { panel.model.theme = theme }
    }

    /// Puts the statuses on the item's button: the bar image and what
    /// VoiceOver reads (AC-G15). Returns the image, whose width sizes the item.
    @discardableResult
    static func apply(
        _ tools: [ToolStatus], now: Date, theme: Theme, highlighted: Bool,
        height: CGFloat, scale: CGFloat, to button: NSButton
    ) -> NSImage? {
        let image = BarRenderer.image(Bar.segments(tools), theme: theme, highlighted: highlighted, height: height, scale: scale)
        button.image = image
        button.setAccessibilityLabel(Bar.accessibilityLabel)
        button.setAccessibilityValue(Bar.accessibilityValue(tools, now: now))
        return image
    }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showMenu(from: sender)
        } else {
            panel.toggle(below: sender, origin: .current(item: sender))
        }
    }

    /// Right-click (or Control-click): Refresh now and Quit.
    private func showMenu(from button: NSStatusBarButton) {
        panel.close(returnFocus: false)
        let menu = NSMenu()
        let refresh = NSMenuItem(title: "Refresh Now", action: #selector(refreshNow), keyEquivalent: "")
        refresh.target = self
        menu.addItem(refresh)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Harness Gauge", action: #selector(quit), keyEquivalent: "")
        quit.target = self
        menu.addItem(quit)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 4), in: button)
    }

    @objc private func refreshNow() { store.refresh(force: true) }

    @objc private func quit() { NSApp.terminate(nil) }
}
