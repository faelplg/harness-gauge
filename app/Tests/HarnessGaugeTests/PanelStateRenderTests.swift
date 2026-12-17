import AppKit
import SwiftUI
import Testing
@testable import HarnessGauge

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

    /// A store that read `first`, then failed the whole check (slice1-c: start, fail, Refresh).
    private func storeAfterAFailedCheck(first: [HarnessReport]) async -> QuotaStore {
        var fail = first.isEmpty
        let store = QuotaStore(collect: { _ in
            if fail { throw CollectorError.failed("The collector exited with code 1.") }
            return first
        }, log: { _ in })
        await store.refresh()?.value
        fail = true
        await store.refresh()?.value
        #expect(store.failure != nil)
        return store
    }

    private func tools(_ store: QuotaStore, at time: Date? = nil) -> [ToolStatus] {
        Status.tools(
            reports: store.reports, now: time ?? now, failure: store.failure,
            lastAttempt: store.lastAttempt, lastReadings: store.lastReadings
        )
    }

    private func noFailureLines(_ drawn: [String]) -> Bool {
        !drawn.contains { $0.hasSuffix("cause") }
    }

    @Test func aWholeFailedCheckKeepsAFreshReadingWithItsNumbers() async throws {
        // Claude Code read 1 min ago; Codex never read.
        let store = await storeAfterAFailedCheck(first: [try Fixture.report(minutesAgo: 1)])
        let tools = tools(store)
        let drawn = try drawnTexts(tools, checkFailed: true)
        #expect(PanelText.checked(lastAttempt: store.lastAttempt, isRefreshing: false, checkFailed: true, now: now)
            == "Couldn't check usage. Try Refresh.")
        #expect(noFailureLines(drawn), "\(drawn)")
        #expect(drawn.contains("Claude Code data age"))
        #expect(drawn.contains("Claude Code, 5-hour limit: %"))
        #expect(PanelText.dataAge(tools[0], now: now) == "Updated 1 min ago")
        #expect(PanelText.dataAge(tools[0], now: now, spoken: true) == "Updated 1 minute ago")
        #expect(PanelText.dataAgeGlyph(tools[0]) == nil)
        #expect(PanelText.rows(tools[0], now: now).map(\.pctText) == ["45%", "52%"])
        #expect(Bar.segments(tools)[0] == BarSegment(tool: .claude, glyph: .lasts, text: "45%"))
        #expect(Bar.accessibilityValue(tools, now: now).hasPrefix("Claude Code, 5-hour limit, 45% used, lasts until reset"))
    }

    @Test func aWholeFailedCheckShowsAnOlderReadingAsOldData() async throws {
        let store = await storeAfterAFailedCheck(first: [
            try Fixture.report(minutesAgo: 1),
            try Fixture.report("codex", status: "stale", windows: [Fixture.fiveHour(62)], minutesAgo: 3 * 24 * 60),
        ])
        // Two hours on, Claude Code's reading is old too.
        let later = now.addingTimeInterval(2 * 3600)
        let tools = tools(store, at: later)
        let drawn = try drawnTexts(tools, checkFailed: true)
        #expect(noFailureLines(drawn), "\(drawn)")
        #expect(tools.map { PanelText.dataAge($0, now: later) } == [
            "Last reading 2h ago · numbers are old", "Last reading 3d ago · numbers are old",
        ])
        #expect(PanelText.dataAge(tools[1], now: later, spoken: true) == "Last reading 3 days ago, numbers are old")
        #expect(tools.map(PanelText.dataAgeGlyph) == [.old, .old])
        #expect(PanelText.rows(tools[1], now: later).map(\.isOld) == [true])
        #expect(drawn.contains("Codex, 5-hour limit: %"))
        #expect(Bar.segments(tools) == [
            BarSegment(tool: .claude, glyph: .old, text: "–"), BarSegment(tool: .codex, glyph: .old, text: "–"),
        ])
        #expect(Bar.accessibilityValue(tools, now: later)
            == "Claude Code, old data, last reading 2 hours ago. Codex, old data, last reading 3 days ago")
    }

    @Test func aWholeFailedCheckBeforeAnyReadingSaysNoReadingYet() async throws {
        let store = await storeAfterAFailedCheck(first: [])
        let tools = tools(store)
        let drawn = try drawnTexts(tools, checkFailed: true)
        #expect(noFailureLines(drawn), "\(drawn)")
        #expect(drawn.contains("Claude Code data age") && drawn.contains("Codex data age"))
        #expect(tools.map { PanelText.dataAge($0, now: now) } == ["No reading yet", "No reading yet"])
        #expect(tools.map { PanelText.dataAge($0, now: now, spoken: true) } == ["No reading yet", "No reading yet"])
        #expect(tools.map(PanelText.dataAgeGlyph) == [nil, nil])
        #expect(Bar.segments(tools) == [
            BarSegment(tool: .claude, glyph: .empty, text: "–"), BarSegment(tool: .codex, glyph: .empty, text: "–"),
        ])
        #expect(Bar.accessibilityValue(tools, now: now) == "Claude Code, no reading yet. Codex, no reading yet")
    }

    @Test(arguments: [
        ("error", ToolData.error(cause: "Something went wrong while reading. Try Refresh.", lastReading: Fixture.now.addingTimeInterval(-60))),
        ("invalid", ToolData.error(cause: "The last reading couldn't be understood.", lastReading: Fixture.now.addingTimeInterval(-60))),
        ("unavailable", ToolData.notFound(message: "No Codex session in the last 8 days. Use Codex once to record one.")),
    ])
    func aWholeFailedCheckKeepsAToolsLatestStateNotAnOlderGoodReading(status: String, expected: ToolData) async throws {
        // A good reading, then a run where Codex alone failed, then the whole check fails.
        let good = [try Fixture.report(minutesAgo: 1), try Fixture.report("codex", minutesAgo: 1)]
        let codexFailed = try Fixture.report(
            "codex", status: status, windows: [], minutesAgo: nil,
            message: status == "invalid" ? "The last reading couldn't be understood."
                : status == "unavailable" ? "No Codex session in the last 8 days. Use Codex once to record one." : "Boom"
        )
        var run = 0
        let store = QuotaStore(collect: { _ in
            run += 1
            switch run {
            case 1: return good
            case 2: return [good[0], codexFailed]
            default: throw CollectorError.failed("The collector exited with code 1.")
            }
        }, log: { _ in })
        for _ in 0..<3 { await store.refresh()?.value }
        #expect(store.failure != nil)
        let tools = tools(store)
        // Codex's numbers were already rejected: the failed check does not bring them back.
        #expect(tools[1].data == expected)
        #expect(PanelText.rows(tools[1], now: now).isEmpty)
        #expect(!(Bar.segments(tools)[1].text ?? "").contains("%"))
        // Claude Code's latest report was good: it keeps its numbers.
        #expect(Bar.segments(tools)[0] == BarSegment(tool: .claude, glyph: .lasts, text: "45%"))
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
