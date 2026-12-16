import AppKit
import SwiftUI
import Testing
@testable import QuotaPill

/// What the panel actually draws in a failure (design §4.2, §4.7): every panel
/// text publishes a region in debug builds, so the regions of an offscreen
/// render name the lines on screen.
@MainActor
struct PanelStateRenderTests {
    private let now = Fixture.now

    init() { _ = NSApplication.shared }

    private func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }

    /// The ids of the text regions `PanelContent` draws for these tools.
    private func drawnTexts(_ tools: [ToolStatus], checkFailed: Bool) throws -> [String] {
        final class Sink {
            var ids: [String] = []
            func record(_ ids: [String]) { self.ids = ids }
        }
        let sink = Sink()
        let view = PanelContent(
            tools: tools, lastAttempt: now, checkFailed: checkFailed, now: now,
            theme: Theme(appearance: .light, increaseContrast: false), animated: false
        )
        .overlayPreferenceValue(CaptureRegionKey.self) { regions in
            let _ = sink.record(regions.map(\.id))
            Color.clear
        }
        let renderer = ImageRenderer(content: view)
        #expect(renderer.cgImage != nil)
        return sink.ids
    }

    @Test func aWholeFailedCheckShowsOnlyTheHeaderLineAndTheToolNames() throws {
        // Start with readings, then the whole check fails (slice1-c).
        let tools = Status.tools(
            reports: [], now: now, failure: "The collector exited with code 1.", lastAttempt: now,
            lastReadings: ["claude": ago(0), "codex": ago(2 * 60)]
        )
        let drawn = try drawnTexts(tools, checkFailed: true)
        #expect(drawn.contains("checked"))
        #expect(drawn.contains("Claude Code name"))
        #expect(drawn.contains("Codex name"))
        // No per-tool "Couldn't read usage …" line, no cause line, no rows.
        #expect(drawn.filter { $0.hasSuffix("data age") || $0.hasSuffix("cause") || $0.contains("limit") }.isEmpty, "\(drawn)")
        // VoiceOver reads each tool header as its name only.
        for status in tools {
            #expect(PanelText.dataAge(status, now: now, spoken: true) == nil)
            #expect(PanelText.dataAgeGlyph(status) == nil)
        }
    }

    @Test func aSingleToolFailureStillShowsItsLineAndCause() throws {
        let failed = try Fixture.report("codex", status: "error", windows: [], minutesAgo: nil, message: "EACCES: permission denied")
        let tools = Status.tools(
            reports: [try Fixture.report(), failed], now: now, failure: nil, lastAttempt: now, lastReadings: ["codex": ago(2 * 60)]
        )
        let drawn = try drawnTexts(tools, checkFailed: false)
        #expect(drawn.contains("Codex data age"))
        #expect(drawn.contains("Codex cause"))
        #expect(PanelText.dataAge(tools[1], now: now) == "Couldn't read usage · last reading 2h ago")
        #expect(PanelText.dataAgeGlyph(tools[1]) == .error)
        #expect(tools[1].data == .error(cause: "Something went wrong while reading. Try Refresh.", lastReading: ago(2 * 60)))
    }
}
