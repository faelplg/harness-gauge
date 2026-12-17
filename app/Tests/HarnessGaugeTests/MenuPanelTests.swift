import AppKit
import Testing
@testable import HarnessGauge

struct MenuPanelTests {
    private let screen = CGRect(x: 0, y: 24, width: 1440, height: 852)
    private let size = CGSize(width: 352, height: 300)

    @Test func centersThePanelBelowTheIcon() {
        let anchor = CGRect(x: 900, y: 876, width: 80, height: 24)

        #expect(menuPanelFrame(anchor: anchor, visibleFrame: screen, size: size)
            == CGRect(x: 764, y: 572, width: 352, height: 300))
    }

    @Test func clampsThePanelAtBothScreenEdges() {
        let left = CGRect(x: 0, y: 876, width: 24, height: 24)
        let right = CGRect(x: 1416, y: 876, width: 24, height: 24)

        #expect(menuPanelFrame(anchor: left, visibleFrame: screen, size: size)
            == CGRect(x: 8, y: 572, width: 352, height: 300))
        #expect(menuPanelFrame(anchor: right, visibleFrame: screen, size: size)
            == CGRect(x: 1080, y: 572, width: 352, height: 300))
    }

    @Test func usesTheSecondaryScreensGlobalCoordinates() {
        let secondary = CGRect(x: -1920, y: 160, width: 1920, height: 1056)
        let anchor = CGRect(x: -1916, y: 1216, width: 80, height: 24)

        #expect(menuPanelFrame(anchor: anchor, visibleFrame: secondary, size: size)
            == CGRect(x: -1912, y: 912, width: 352, height: 300))
    }

    @Test func anchorsBeforeMeasurementAndKeepsTheTopEdgeWhenSizeArrives() {
        let anchor = CGRect(x: 900, y: 876, width: 80, height: 24)
        let estimated = menuPanelFrame(anchor: anchor, visibleFrame: screen, size: .zero)
        let measured = menuPanelFrame(anchor: anchor, visibleFrame: screen, size: size)

        #expect(estimated == CGRect(x: 764, y: 672, width: 352, height: 200))
        #expect(menuPanelFrame(anchor: anchor, visibleFrame: screen, size: CGSize(width: 352, height: 0))
            == estimated)
        #expect(measured.height == 300)
        #expect(measured.midX == estimated.midX)
        #expect(measured.maxY == estimated.maxY)
    }
}

@MainActor
struct MenuPanelControllerTests {
    private let anchorWindow: AnchorWindow
    private let button: NSStatusBarButton
    private let panel: OffscreenPanel
    private let controller: MenuPanelController
    private let probe = KeyProbe()

    init() {
        _ = NSApplication.shared
        let anchor = CGRect(x: 900, y: 876, width: 80, height: 24)
        anchorWindow = AnchorWindow(contentRect: anchor, styleMask: .borderless, backing: .buffered, defer: true)
        button = NSStatusBarButton(frame: CGRect(origin: .zero, size: anchor.size))
        anchorWindow.contentView = button
        panel = OffscreenPanel()
        controller = MenuPanelController(store: QuotaStore(), panel: panel)
        // Deliver sizes explicitly so SwiftUI layout cannot supply one before the test does.
        panel.contentView = probe
        panel.makeFirstResponder(probe)
        // Captures the model only: the controller owns the panel, so capturing it would leak both.
        panel.ringState = { [model = controller.model] in model.showsFocusRing }
    }

    @Test func appliesAMeasurementReceivedWhileHiddenBeforeShowing() {
        defer { controller.teardown() }
        #expect(!controller.isOpen)
        controller.resize(to: CGSize(width: 352, height: 259))
        #expect(panel.frame.origin == .zero)

        controller.open(below: button, origin: .pointer)

        #expect(panel.frameWhenShown == CGRect(x: 764, y: 613, width: 352, height: 259))
    }

    @Test func placesThePanelBeforeShowingWithoutAMeasurement() {
        defer { controller.teardown() }

        controller.open(below: button, origin: .pointer)

        #expect(panel.frameWhenShown == CGRect(x: 764, y: 672, width: 352, height: 200))
    }

    @Test func lateMeasurementResizesTheOpenPanelKeepingItsTopEdge() throws {
        defer { controller.teardown() }
        controller.open(below: button, origin: .pointer)
        let initial = try #require(panel.frameWhenShown)
        #expect(controller.isOpen)

        controller.resize(to: CGSize(width: 352, height: 300))

        #expect(panel.frame.size == CGSize(width: 352, height: 300))
        #expect(panel.frame.midX == initial.midX)
        #expect(panel.frame.maxY == initial.maxY)
    }

    // AC-G14: focus ring only after keyboard use.

    @Test func pointerOpenIsKeyWithTheRingHiddenAndEscStillCloses() {
        defer { controller.teardown() }

        controller.open(below: button, origin: .pointer)

        #expect(panel.madeKey)
        #expect(controller.model.openCount == 1)
        #expect(panel.ringWhenShown == false)
        #expect(controller.model.showsFocusRing == false)

        panel.cancelOperation(nil)

        #expect(!controller.isOpen)
    }

    @Test(arguments: [PanelOpenOrigin.keyboard, .voiceOver])
    func keyboardAndVoiceOverOpensFocusTheFirstRowWithTheRingShown(origin: PanelOpenOrigin) {
        defer { controller.teardown() }

        controller.open(below: button, origin: origin)

        #expect(panel.madeKey)
        #expect(controller.model.openCount == 1)
        #expect(panel.ringWhenShown == true)

        panel.cancelOperation(nil)

        #expect(!controller.isOpen)
    }

    @Test(arguments: [(UInt16(48), "\t"), (UInt16(125), "\u{F701}")])
    func theFirstTabOrArrowAfterAPointerOpenOnlyShowsTheRing(key: (code: UInt16, characters: String)) throws {
        defer { controller.teardown() }
        controller.open(below: button, origin: .pointer)

        panel.sendEvent(try keyDown(key.code, key.characters))

        // Consumed: focus stays on the first row and the ring appears there.
        #expect(controller.model.showsFocusRing)
        #expect(panel.forwardedKeys.isEmpty)
        #expect(controller.model.openCount == 1)

        // Later Tabs and arrows reach the content and move focus as usual.
        panel.sendEvent(try keyDown(48, "\t"))
        panel.sendEvent(try keyDown(125, "\u{F701}"))
        #expect(panel.forwardedKeys == [48, 125])
    }

    @Test func shiftTabAfterAPointerOpenAlsoOnlyShowsTheRing() throws {
        defer { controller.teardown() }
        controller.open(below: button, origin: .pointer)

        panel.sendEvent(try keyDown(48, "\u{19}", modifiers: .shift))

        #expect(controller.model.showsFocusRing)
        #expect(panel.forwardedKeys.isEmpty)
    }

    @Test func shortcutsAndOtherKeysAfterAPointerOpenPassThroughWithTheRingHidden() throws {
        defer { controller.teardown() }
        controller.open(below: button, origin: .pointer)
        let keys: [(UInt16, String, NSEvent.ModifierFlags)] = [
            (48, "\t", .control), (48, "\t", .option), (48, "\t", .command),
            (125, "\u{F701}", .command), (125, "\u{F701}", .control),
            (125, "\u{F701}", .option), (125, "\u{F701}", .shift),
            (36, "\r", []), (49, " ", []), (15, "r", []),
        ]

        for (code, characters, modifiers) in keys {
            panel.sendEvent(try keyDown(code, characters, modifiers: modifiers.union(code == 125 ? [.function, .numericPad] : [])))
        }

        #expect(panel.forwardedKeys == keys.map(\.0))
        #expect(controller.model.showsFocusRing == false)
        #expect(controller.isOpen)
    }

    @Test(arguments: [PanelOpenOrigin.pointer, .keyboard])
    func escPassesThroughAndClosesThePanel(origin: PanelOpenOrigin) throws {
        defer { controller.teardown() }
        controller.open(below: button, origin: origin)

        panel.sendEvent(try keyDown(53, "\u{1B}"))

        #expect(panel.forwardedKeys == [53])
        #expect(!controller.isOpen)
    }

    @Test func aKeyboardOpenAfterAPointerOpenShowsTheRingAgain() {
        defer { controller.teardown() }
        controller.open(below: button, origin: .pointer)
        controller.toggle(below: button, origin: .pointer)
        #expect(!controller.isOpen)

        controller.toggle(below: button, origin: .keyboard)

        #expect(controller.isOpen)
        #expect(panel.ringWhenShown == true)
        #expect(controller.model.openCount == 2)
    }

    /// The ring is already hidden when the panel is ordered front, so no
    /// frame shows it after a keyboard open (or a Tab) left it on.
    @Test func aPointerOpenAfterAKeyboardOpenHidesTheRingBeforeShowing() throws {
        defer { controller.teardown() }
        controller.open(below: button, origin: .keyboard)
        #expect(panel.ringWhenShown == true)
        controller.close(returnFocus: false)

        controller.open(below: button, origin: .pointer)

        #expect(panel.ringWhenShown == false)
        #expect(controller.model.showsFocusRing == false)
    }

    private func keyDown(_ keyCode: UInt16, _ characters: String, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
        ))
    }

    /// The panel's first responder: lets AppKit interpret keys as in the app,
    /// so Esc reaches the panel's cancelOperation.
    private final class KeyProbe: NSView {
        override var acceptsFirstResponder: Bool { true }

        override func keyDown(with event: NSEvent) {
            interpretKeyEvents([event])
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool { false }
    }

    private final class AnchorWindow: NSWindow {
        override var screen: NSScreen? { FixtureScreen() }
    }

    private final class FixtureScreen: NSScreen {
        override var visibleFrame: CGRect { CGRect(x: 0, y: 24, width: 1440, height: 852) }
    }

    private final class OffscreenPanel: MenuPanel {
        private(set) var frameWhenShown: CGRect?
        private(set) var madeKey = false
        /// Whether the ring was allowed at the moment the panel was ordered front.
        private(set) var ringWhenShown: Bool?
        var ringState: (() -> Bool)?
        override var isVisible: Bool { frameWhenShown != nil }

        override func makeKeyAndOrderFront(_ sender: Any?) {
            frameWhenShown = frame
            madeKey = true
            ringWhenShown = ringState?()
        }

        override func orderOut(_ sender: Any?) {
            frameWhenShown = nil
        }

        /// Key codes that got past `onKeyDown` to AppKit's dispatch.
        private(set) var forwardedKeys: [UInt16] = []

        override func forward(_ event: NSEvent) {
            if event.type == .keyDown { forwardedKeys.append(event.keyCode) }
            super.forward(event)
        }
    }
}
