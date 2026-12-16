import Foundation
import Testing
@testable import QuotaPill

/// AC3: one tool's malformed reading degrades that tool to unavailable and
/// never breaks, or borrows numbers from, the other tool.
struct DecodingTests {
    private let now = try! Date("2026-10-10T03:00:00Z", strategy: .iso8601)

    /// The collector's output before the fix for a Claude limit without a
    /// "kind": the window has no id or label.
    @Test func aClaudeWindowWithoutAKindMakesClaudeCodeUnavailableAndKeepsCodex() throws {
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
        guard case .notFound = tools[0].data else {
            Issue.record("Claude Code should be unavailable, got \(tools[0].data)")
            return
        }
        #expect(Bar.segments(tools) == [
            BarSegment(tool: .claude, glyph: .empty, text: "–"),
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
}
