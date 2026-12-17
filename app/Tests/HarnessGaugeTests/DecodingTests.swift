import Foundation
import Testing
@testable import HarnessGauge

/// AC3: one tool's malformed reading degrades that tool to unavailable and
/// never breaks, or borrows numbers from, the other tool.
@MainActor
struct DecodingTests {
    private let now = try! Date("2026-10-10T03:00:00Z", strategy: .iso8601)

    /// The collector's output before the fix for a Claude limit without a
    /// "kind": the window has no id or label.
    @Test func aClaudeWindowWithoutAKindIsAClaudeCodeErrorAndKeepsCodex() throws {
        let json = #"""
        [
          {"harness": "claude", "name": "Claude Code", "short": "CC", "status": "ok", "dataAsOf": "2026-10-10T02:59:00Z",
           "windows": [{"id": "seven_day", "label": "Week", "windowMinutes": 10080, "usedPct": 55, "resetsAt": "2026-10-12T03:00:00Z"},
                       {"usedPct": 40, "resetsAt": "2026-10-10T05:00:00Z"}]},
          {"harness": "codex", "name": "Codex", "short": "CX", "status": "ok", "dataAsOf": "2026-10-10T02:58:00Z",
           "windows": [{"id": "primary", "label": "5h", "windowMinutes": 300, "usedPct": 42}]}
        ]
        """#
        let reports = try Collector.decode(Data(json.utf8))
        let tools = Status.tools(reports: reports, now: now, lastAttempt: now)
        // Claude Code is not shown as a weekly-only account with a current 55%.
        guard case .error(cause: "The last reading couldn't be understood.", lastReading: nil) = tools[0].data else {
            Issue.record("Claude Code should be an error, got \(tools[0].data)")
            return
        }
        #expect(Bar.segments(tools) == [
            BarSegment(tool: .claude, glyph: .error, text: "–"),
            BarSegment(tool: .codex, glyph: .lasts, text: "42%"),
        ])
    }

    @Test func aReportThatCannotBeDecodedLeavesTheOtherToolUsable() throws {
        let json = #"""
        [
          {"name": "Claude Code", "status": "ok", "windows": []},
          {"harness": "codex", "name": "Codex", "short": "CX", "status": "ok", "dataAsOf": "2026-10-10T02:58:00Z",
           "windows": [{"id": "primary", "label": "5h", "windowMinutes": 300, "usedPct": 42}]}
        ]
        """#
        let reports = try Collector.decode(Data(json.utf8))
        #expect(reports.map(\.harness) == ["codex"])
        let segments = Bar.segments(Status.tools(reports: reports, now: now, lastAttempt: now))
        #expect(segments == [
            BarSegment(tool: .claude, glyph: .empty, text: "–"),
            BarSegment(tool: .codex, glyph: .lasts, text: "42%"),
        ])
    }

    private func decode(_ json: String) throws -> [ToolStatus] {
        Status.tools(reports: try Collector.decode(Data(json.utf8)), now: now, lastAttempt: now)
    }

    private let codexOK = #"""
      {"harness": "codex", "name": "Codex", "status": "ok", "dataAsOf": "2026-10-10T02:58:00Z",
       "windows": [{"id": "primary", "label": "5h", "windowMinutes": 300, "usedPct": 42}]}
    """#

    @Test(arguments: [#""usedPct": null"#, #""detail": "no usedPct""#])
    func aFiveHourWindowWithoutAPercentIsAnError(usedPct: String) throws {
        let tools = try decode("""
        [
          {"harness": "claude", "name": "Claude Code", "status": "ok", "dataAsOf": "2026-10-10T02:59:00Z",
           "windows": [{"id": "five_hour", "label": "5h", "windowMinutes": 300, \(usedPct)},
                       {"id": "seven_day", "label": "Week", "windowMinutes": 10080, "usedPct": 55}]},
        \(codexOK)
        ]
        """)
        // Not a weekly-only account with a current 55%.
        #expect(tools[0].data == .error(cause: "The last reading couldn't be understood.", lastReading: nil))
        #expect(Bar.segments(tools) == [
            BarSegment(tool: .claude, glyph: .error, text: "–"),
            BarSegment(tool: .codex, glyph: .lasts, text: "42%"),
        ])
    }

    @Test func aWeeklyWindowWithoutAPercentIsAnError() throws {
        let tools = try decode("""
        [
          {"harness": "claude", "name": "Claude Code", "status": "ok", "dataAsOf": "2026-10-10T02:59:00Z",
           "windows": [{"id": "five_hour", "label": "5h", "windowMinutes": 300, "usedPct": 45},
                       {"id": "seven_day", "label": "Week", "windowMinutes": 10080, "usedPct": null}]},
        \(codexOK)
        ]
        """)
        #expect(Bar.segments(tools)[0] == BarSegment(tool: .claude, glyph: .error, text: "–"))
    }

    @Test func unknownAndCreditWindowsBesideAFiveHourLimitKeepTheToolUsable() throws {
        let tools = try decode("""
        [
          {"harness": "claude", "name": "Claude Code", "status": "ok", "dataAsOf": "2026-10-10T02:59:00Z",
           "windows": [{"id": "five_hour", "label": "5h", "windowMinutes": 300, "usedPct": 45},
                       {"id": "future_window", "label": "future_window", "usedPct": 5},
                       {"id": "spend_limit", "label": "Spend limit", "usedPct": null},
                       {"id": "credits", "label": "Credits", "windowMinutes": 300, "usedPct": null, "creditBalance": true}]},
        \(codexOK)
        ]
        """)
        #expect(tools[0].limits.map(\.kind) == [.fiveHour])
        #expect(Bar.segments(tools) == [
            BarSegment(tool: .claude, glyph: .lasts, text: "45%"),
            BarSegment(tool: .codex, glyph: .lasts, text: "42%"),
        ])
    }

    @Test func aCodexWeeklyOnlyAccountDecodesAndShowsItsWeeklyLimit() throws {
        let tools = try decode(#"""
        [
          {"harness": "codex", "name": "Codex", "status": "ok", "dataAsOf": "2026-10-10T02:58:00Z",
           "windows": [{"id": "primary", "label": "Week", "windowMinutes": 10080, "usedPct": 22}]}
        ]
        """#)
        #expect(tools[1].weeklyOnly)
        #expect(Bar.segments(tools)[1] == BarSegment(tool: .codex, glyph: .lasts, text: "22%"))
    }

    @Test(arguments: [#""windows": "bad""#, #""windows": {}"#])
    func windowsThatAreNotAListAreAnError(windows: String) throws {
        let tools = try decode("""
        [{"harness": "claude", "name": "Claude Code", "status": "ok", "dataAsOf": "2026-10-10T02:59:00Z", \(windows)}]
        """)
        #expect(tools[0].data == .error(cause: "The last reading couldn't be understood.", lastReading: nil))
    }

    @Test func collectorOutputWhereNoReportDecodesIsAFailureNotEmpty() async throws {
        let output = Data(#"[null, {"name": "Claude Code"}]"#.utf8)
        #expect(throws: CollectorError.self) { try Collector.decode(output) }
        #expect(try Collector.decode(Data("[]".utf8)).isEmpty)
        let store = QuotaStore { _ in try Collector.decode(output) }
        await store.refresh()?.value
        #expect(store.failure == "The app could not read the collector output.")
        let segments = Bar.segments(Status.tools(reports: store.reports, now: now, failure: store.failure, lastAttempt: now))
        // The header says the check failed; with no good reading yet, no tool shows an error (§4.7).
        #expect(segments.map(\.glyph) == [.empty, .empty])
    }

    @Test(arguments: [-1.0, -0.5])
    func aNegativePercentOnALimitIsAnErrorNeverZeroPercent(pct: Double) throws {
        let tools = try decode("""
        [
          {"harness": "claude", "name": "Claude Code", "status": "ok", "dataAsOf": "2026-10-10T02:59:00Z",
           "windows": [{"id": "five_hour", "label": "5h", "windowMinutes": 300, "usedPct": \(pct)},
                       {"id": "seven_day", "label": "Week", "windowMinutes": 10080, "usedPct": 55}]},
        \(codexOK)
        ]
        """)
        #expect(tools[0].data == .error(cause: "The last reading couldn't be understood.", lastReading: nil))
        #expect(Bar.segments(tools) == [
            BarSegment(tool: .claude, glyph: .error, text: "–"),
            BarSegment(tool: .codex, glyph: .lasts, text: "42%"),
        ])
    }

    @Test func aNonFinitePercentOnALimitIsAnError() throws {
        // JSON cannot carry NaN or infinity, so this one is built in code.
        let window = QuotaWindow(
            id: "five_hour", label: "5h", usedPct: .infinity, creditBalance: nil, resetsAt: nil,
            detail: nil, windowMinutes: 300, pace: nil
        )
        #expect(!HarnessReport.isUsable(window))
        let nan = QuotaWindow(
            id: "seven_day", label: "Week", usedPct: .nan, creditBalance: nil, resetsAt: nil,
            detail: nil, windowMinutes: 10080, pace: nil
        )
        #expect(!HarnessReport.isUsable(nan))
    }

    @Test func overOneHundredStaysValidAndOtherWindowsKeepTheirRules() throws {
        let tools = try decode("""
        [
          {"harness": "claude", "name": "Claude Code", "status": "ok", "dataAsOf": "2026-10-10T02:59:00Z",
           "windows": [{"id": "five_hour", "label": "5h", "windowMinutes": 300, "usedPct": 112.5},
                       {"id": "spend_limit", "label": "Spend limit", "usedPct": -3},
                       {"id": "credits", "label": "Credits", "windowMinutes": 300, "usedPct": -1, "creditBalance": true}]},
        \(codexOK)
        ]
        """)
        #expect(Bar.segments(tools)[0] == BarSegment(tool: .claude, glyph: .reached, text: "100%"))
    }

    @Test func aReportThatCannotBeDecodedIsLoggedAndItsToolStaysNotFound() throws {
        var logged: [String] = []
        let reports = try Collector.decode(Data("""
        [
          {"name": "Claude Code", "status": "ok", "windows": []},
          {"harness": "claude", "name": "Claude Code", "status": ["sk-123"], "windows": []},
          \(codexOK)
        ]
        """.utf8), log: { logged.append($0) })
        #expect(reports.map(\.harness) == ["codex"])
        // Which report, and why, never the values it carried.
        #expect(logged == [
            "Harness Gauge: dropped report 1 of 3 (no tool name): missing \"harness\"",
            "Harness Gauge: dropped report 2 of 3 (claude): unreadable \"status\"",
        ])
        #expect(!logged.joined().contains("sk-123"))
        let tools = Status.tools(reports: reports, now: now, failure: nil, lastAttempt: now)
        #expect(tools[0].data == .notFound(message: "The last refresh returned no Claude Code reading."))
    }

    @Test func outputWhereNothingDecodesIsLoggedReportByReportBeforeItFails() throws {
        var logged: [String] = []
        #expect(throws: CollectorError.self) {
            try Collector.decode(Data(#"[{"harness": "codex", "windows": []}]"#.utf8), log: { logged.append($0) })
        }
        #expect(logged == ["Harness Gauge: dropped report 1 of 1 (codex): missing \"name\""])
    }

    @Test(arguments: ["300.5", "\"300\"", "-300", "0", "true"])
    func aMalformedWindowLengthIsAnInvalidReadingNotAnUnknownWindow(length: String) throws {
        // Erased to "unknown", it would leave the weekly window alone: Claude Code current and weekly-only.
        let tools = try decode("""
        [
          {"harness": "claude", "name": "Claude Code", "status": "ok", "dataAsOf": "2026-10-10T02:59:00Z",
           "windows": [{"id": "five_hour", "label": "5h", "windowMinutes": \(length), "usedPct": 45},
                       {"id": "seven_day", "label": "Week", "windowMinutes": 10080, "usedPct": 55}]},
        \(codexOK)
        ]
        """)
        #expect(tools[0].data == .error(cause: "The last reading couldn't be understood.", lastReading: nil))
        #expect(!tools[0].weeklyOnly)
        #expect(Bar.segments(tools)[0] == BarSegment(tool: .claude, glyph: .error, text: "–"))
    }

    @Test func anAbsentOrNullWindowLengthIsStillAnUnknownWindow() throws {
        let tools = try decode("""
        [
          {"harness": "claude", "name": "Claude Code", "status": "ok", "dataAsOf": "2026-10-10T02:59:00Z",
           "windows": [{"id": "five_hour", "label": "5h", "windowMinutes": 300, "usedPct": 45},
                       {"id": "spend_limit", "label": "Spend limit", "usedPct": 10},
                       {"id": "future_window", "label": "Later", "windowMinutes": null, "usedPct": 20}]},
        \(codexOK)
        ]
        """)
        #expect(tools[0].limits.map(\.kind) == [.fiveHour])
        #expect(Bar.segments(tools)[0] == BarSegment(tool: .claude, glyph: .lasts, text: "45%"))
    }
}
