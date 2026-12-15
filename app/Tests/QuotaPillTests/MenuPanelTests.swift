import AppKit
import Testing
@testable import QuotaPill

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

    init() {
        _ = NSApplication.shared
        let anchor = CGRect(x: 900, y: 876, width: 80, height: 24)
        anchorWindow = AnchorWindow(contentRect: anchor, styleMask: .borderless, backing: .buffered, defer: true)
        button = NSStatusBarButton(frame: CGRect(origin: .zero, size: anchor.size))
        anchorWindow.contentView = button
        panel = OffscreenPanel()
        controller = MenuPanelController(store: QuotaStore(), panel: panel)
        // Deliver sizes explicitly so SwiftUI layout cannot supply one before the test does.
        panel.contentView = NSView()
    }

    @Test func appliesAMeasurementReceivedWhileHiddenBeforeShowing() {
        defer { controller.teardown() }
        #expect(!controller.isOpen)
        controller.resize(to: CGSize(width: 352, height: 259))
        #expect(panel.frame.origin == .zero)

        controller.open(below: button)

        #expect(panel.frameWhenShown == CGRect(x: 764, y: 613, width: 352, height: 259))
    }

    @Test func placesThePanelBeforeShowingWithoutAMeasurement() {
        defer { controller.teardown() }

        controller.open(below: button)

        #expect(panel.frameWhenShown == CGRect(x: 764, y: 672, width: 352, height: 200))
    }

    @Test func lateMeasurementResizesTheOpenPanelKeepingItsTopEdge() throws {
        defer { controller.teardown() }
        controller.open(below: button)
        let initial = try #require(panel.frameWhenShown)
        #expect(controller.isOpen)

        controller.resize(to: CGSize(width: 352, height: 300))

        #expect(panel.frame.size == CGSize(width: 352, height: 300))
        #expect(panel.frame.midX == initial.midX)
        #expect(panel.frame.maxY == initial.maxY)
    }

    private final class AnchorWindow: NSWindow {
        override var screen: NSScreen? { FixtureScreen() }
    }

    private final class FixtureScreen: NSScreen {
        override var visibleFrame: CGRect { CGRect(x: 0, y: 24, width: 1440, height: 852) }
    }

    private final class OffscreenPanel: MenuPanel {
        private(set) var frameWhenShown: CGRect?
        override var isVisible: Bool { frameWhenShown != nil }

        override func makeKeyAndOrderFront(_ sender: Any?) {
            frameWhenShown = frame
        }

        override func orderOut(_ sender: Any?) {
            frameWhenShown = nil
        }
    }
}
