import AppKit
import Observation
import SwiftUI
import Testing
@testable import HarnessGauge

/// AC-G14: what a focused control actually draws, with the ring allowed or not.
/// Serialized: each test turns the main run loop while its window is key.
@MainActor @Suite(.serialized)
struct FocusRingRenderTests {
    private let themes = [Theme(appearance: .dark, increaseContrast: false), Theme(appearance: .light, increaseContrast: false)]

    init() { _ = NSApplication.shared }

    /// The first row in an offscreen panel asked to become key. Opened
    /// as after a click (ring hidden), the panel is pixel-identical to one
    /// nothing has focused: no custom ring and no blue system ring. Allowed,
    /// the custom ring appears on the focused row in the theme's focus colour;
    /// hidden again, it goes, and focus stays on the row.
    @Test func aFocusedRowDrawsTheRingOnlyWhenItIsAllowed() throws {
        for theme in themes {
            let rows = Fixture.tools([try Fixture.report()])
            let unfocused = try PanelWindow(rows, theme: theme, key: false)
            defer { unfocused.close() }
            let baseline = try unfocused.snapshot()

            let panel = try PanelWindow(rows, theme: theme, key: true, showsFocusRing: false)
            defer { panel.close() }
            #expect(try panel.snapshot().differingPixels(from: baseline).isEmpty, "a ring drawn while hidden in \(theme.name)")

            panel.state.showsFocusRing = true
            let ring = try panel.waitForSnapshot { $0.hasRing(over: baseline) }
                .differingPixels(from: baseline)
            #expect(ring.count > 1000, "no ring on the focused row in \(theme.name), \(panel.keyState)")
            let inFocusColour = ring.filter { $0.isClose(to: theme.focus) }.count
            #expect(Double(inFocusColour) >= 0.9 * Double(ring.count), "the change is not the focus ring in \(theme.name)")

            panel.state.showsFocusRing = false
            let hidden = try panel.waitForSnapshot { $0.sameSize(as: baseline) && $0.differingPixels(from: baseline).isEmpty }
            #expect(hidden.differingPixels(from: baseline).isEmpty, "a ring still drawn while hidden in \(theme.name)")

            // Focus stayed on the row: allowing the ring again shows it there.
            panel.state.showsFocusRing = true
            let again = try panel.waitForSnapshot { $0.hasRing(over: baseline) }
            #expect(abs(again.differingPixels(from: baseline).count - ring.count) <= ring.count / 20)
        }
    }

    /// Opened while loading, focus asks for Refresh, which a SwiftUI Button
    /// refuses with keyboard navigation off. When the rows arrive, the first
    /// one takes focus, so a Tab still shows the ring on a row.
    @Test func rowsThatLoadWhileOpenTakeFocus() throws {
        let theme = themes[0]
        let rows = Fixture.tools([try Fixture.report()])
        let unfocused = try PanelWindow(rows, theme: theme, key: false)
        defer { unfocused.close() }
        let baseline = try unfocused.snapshot()

        let panel = try PanelWindow(Fixture.tools([], initial: true), theme: theme, key: true)
        defer { panel.close() }
        panel.state.tools = rows

        let ring = try panel.waitForSnapshot { $0.hasRing(over: baseline) }
            .differingPixels(from: baseline)
        #expect(ring.count > 1000, "no ring on the first row after the rows loaded, \(panel.keyState)")
        #expect(Double(ring.filter { $0.isClose(to: theme.focus) }.count) >= 0.9 * Double(ring.count))
    }

    /// Refresh draws through the same ring as the rows. Its focus cannot be
    /// forced here (a SwiftUI Button takes focus only with keyboard
    /// navigation on in System Settings), so it is drawn with focus given.
    @Test func aFocusedRefreshButtonDrawsTheRingOnlyWhenItIsAllowed() throws {
        for theme in themes {
            func render(focused: Bool, allowed: Bool) throws -> Bitmap {
                let view = RefreshButton(theme: theme, isActive: false, isFocused: focused, action: {})
                    .padding(8)
                    .background(theme.surface.color)
                    .environment(\.showsFocusRing, allowed)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                return try Bitmap(try #require(renderer.cgImage))
            }
            let rest = try render(focused: false, allowed: true)

            #expect(try render(focused: true, allowed: false).differingPixels(from: rest).isEmpty, "\(theme.name)")
            let ring = try render(focused: true, allowed: true).differingPixels(from: rest)
            #expect(ring.count > 200, "no ring on the focused Refresh in \(theme.name)")
            #expect(ring.contains { $0.isClose(to: theme.focus) }, "\(theme.name)")
        }
    }

    @MainActor @Observable final class PanelState {
        var tools: [ToolStatus]
        var showsFocusRing: Bool

        init(tools: [ToolStatus], showsFocusRing: Bool) {
            self.tools = tools
            self.showsFocusRing = showsFocusRing
        }
    }

    private struct Content: View {
        let theme: Theme
        let state: PanelState
        let focusTrigger: Int

        var body: some View {
            PanelContent(tools: state.tools, lastAttempt: nil, now: Fixture.now, theme: theme, focusTrigger: focusTrigger, animated: false)
                .environment(\.showsFocusRing, state.showsFocusRing)
                .fixedSize()
        }
    }

    /// The panel content in an offscreen window: asked to become key with
    /// focus moved to the first row, or neither key nor asked to focus anything.
    @MainActor private final class PanelWindow {
        let state: PanelState
        private let window: NSPanel
        private let host: NSView

        init(_ tools: [ToolStatus], theme: Theme, key: Bool, showsFocusRing: Bool = true) throws {
            state = PanelState(tools: tools, showsFocusRing: showsFocusRing)
            host = NSHostingView(rootView: Content(theme: theme, state: state, focusTrigger: key ? 1 : 0))
            window = KeyPanel(contentRect: CGRect(x: -10_000, y: -10_000, width: 400, height: 600),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            window.setContentSize(host.fittingSize)
            if key { window.makeKeyAndOrderFront(nil) }
            spin()
        }

        /// Reported in failures only. A key window is what the app has, but
        /// SwiftUI applies focus without it, and a background test process
        /// often cannot take key while another app is in front.
        var keyState: String { window.isKeyWindow ? "key window" : "window not key" }

        func spin() {
            for _ in 0..<5 { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            host.layoutSubtreeIfNeeded()
        }

        /// Turns the run loop until a snapshot passes `done`, for up to 5 s, and
        /// returns the last snapshot either way: the caller's expectation fails on it.
        func waitForSnapshot(_ done: (Bitmap) -> Bool) throws -> Bitmap {
            var shot = try snapshot()
            for _ in 0..<50 where !done(shot) {
                spin()
                shot = try snapshot()
            }
            return shot
        }

        func snapshot() throws -> Bitmap {
            // Content that changes height (rows loading) must not be clipped.
            // The first fitting size after a change can be stale, so resize
            // until it holds.
            for _ in 0..<3 where host.frame.size != host.fittingSize {
                window.setContentSize(host.fittingSize)
                host.layoutSubtreeIfNeeded()
            }
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            return try Bitmap(try #require(rep.cgImage))
        }

        func close() { window.orderOut(nil) }
    }

    private final class KeyPanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }
}

private extension Bitmap {
    func sameSize(as other: Bitmap) -> Bool { width == other.width && height == other.height }

    /// Whether this bitmap shows a ring over `baseline`: same size (so not
    /// a layout still settling) and more than a few pixels changed.
    func hasRing(over baseline: Bitmap) -> Bool {
        sameSize(as: baseline) && differingPixels(from: baseline).count > 1000
    }

    /// This bitmap's pixels that differ from `other`'s at the same place.
    func differingPixels(from other: Bitmap) -> [RGB] {
        guard width == other.width, height == other.height else { return pixels }
        // Compares raw bytes: building every RGB is slow in a debug build.
        var found: [RGB] = []
        for i in stride(from: 0, to: bytes.count, by: 4)
        where bytes[i] != other.bytes[i] || bytes[i + 1] != other.bytes[i + 1] || bytes[i + 2] != other.bytes[i + 2] {
            found.append(rgb(at: ((i / 4) % width, (i / 4) / width)))
        }
        return found
    }
}

private extension RGB {
    func isClose(to other: RGB) -> Bool {
        max(abs(red - other.red), abs(green - other.green), abs(blue - other.blue)) < 0.02
    }
}
