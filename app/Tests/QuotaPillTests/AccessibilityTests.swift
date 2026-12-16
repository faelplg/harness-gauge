import Foundation
import Testing
@testable import QuotaPill

/// AC-G15 exact VoiceOver strings, and AC-G19 type sizes.
struct AccessibilityTests {
    private let now = Fixture.now

    @Test func theItemReadsItsLabelAndFullToolNames() throws {
        let tools = Fixture.tools([
            try Fixture.report(windows: [Fixture.fiveHour(85), Fixture.weekly(52)]),
            try Fixture.report("codex", windows: [Fixture.window("primary", minutes: 10080, pct: 22, resetIn: 7320)], minutesAgo: 2),
        ])
        #expect(Bar.accessibilityLabel == "Harness Gauge, 5-hour limits")
        #expect(Bar.accessibilityValue(tools, now: now)
            == "Claude Code, 5-hour limit, 85% used, runs out before reset, no run-out estimate yet, resets in 2 h 10 min. "
            + "Codex, weekly limit, 22% used, lasts until reset, resets in 5 days 2 h")
    }

    @Test func theItemReadsDataStates() throws {
        let stale = try Fixture.report("codex", status: "stale", windows: [Fixture.fiveHour(62)], minutesAgo: 3 * 24 * 60)
        #expect(Bar.accessibilityValue(Fixture.tools([try Fixture.report(windows: [Fixture.fiveHour(100, resetIn: 65)]), stale]), now: now)
            == "Claude Code, 5-hour limit, 100% used, limit reached, resets in 1 h 5 min. Codex, old data, last reading 3 days ago")
        #expect(Bar.accessibilityValue(Fixture.tools([], initial: true), now: now) == "Claude Code, loading. Codex, loading")
        #expect(Bar.accessibilityValue(Fixture.tools([], failure: "x"), now: now)
            == "Claude Code, couldn't read usage, no reading yet. Codex, couldn't read usage, no reading yet")
    }

    @Test func eachPanelRowIsOneElementWithLabelAndValue() throws {
        let tools = Fixture.tools([try Fixture.report(windows: [Fixture.fiveHour(45), Fixture.weekly(52)])])
        let rows = PanelText.rows(tools[0], now: now)
        #expect(rows.map(\.accessibilityLabel) == ["Claude Code, 5-hour limit", "Claude Code, weekly limit"])
        #expect(rows.map(\.accessibilityValue) == [
            "lasts until reset, 45% used, resets in 2 h 10 min",
            "lasts until reset, 52% used, resets in 5 days 2 h",
        ])
        let attention = PanelText.rows(Fixture.tools([try Fixture.report(windows: [Fixture.fiveHour(85)])])[0], now: now)
        #expect(attention.first?.accessibilityValue == "runs out before reset, 85% used, no run-out estimate yet, resets in 2 h 10 min")
    }

    @Test func noAbbreviationAppearsInTheUI() throws {
        let tools = Fixture.tools([try Fixture.report(), try Fixture.report("codex")])
        let texts = [Bar.accessibilityValue(tools, now: now)]
            + tools.flatMap { PanelText.rows($0, now: now).flatMap { [$0.accessibilityLabel, $0.accessibilityValue, $0.reason] } }
        for text in texts {
            #expect(!text.contains("CC") && !text.contains("CX"), "\(text)")
        }
    }

    @Test func typeSizesMeetTheMinimums() {
        #expect(Typography.primarySize >= 13)
        #expect(Typography.titleSize >= 13)
        #expect(Typography.secondarySize >= 11)
    }
}
