import Foundation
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
