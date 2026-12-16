import Foundation
import Testing
@testable import QuotaPill

struct ModelTests {
    @Test func aStaleReportShowsAsOldDataWithoutItsPercentage() throws {
        let json = #"""
        {
          "harness": "claude", "name": "Claude Code", "short": "CC", "status": "stale",
          "windows": [{"id": "seven_day", "label": "Week", "windowMinutes": 10080, "usedPct": 91}],
          "message": "Updates when you use Claude Code.", "dataAsOf": "2026-10-07T03:00:00Z", "staleAge": "3d"
        }
        """#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let report = try decoder.decode(HarnessReport.self, from: Data(json.utf8))
        let now = try Date("2026-10-10T03:00:00Z", strategy: .iso8601)
        let tools = Status.tools(reports: [report], now: now)
        #expect(Bar.segments(tools)[0] == BarSegment(tool: .claude, glyph: .old, text: "–"))
        #expect(report.windows.first?.usedPct == 91)
        #expect(report.windows.first?.windowMinutes == 10080)
        #expect(report.message == "Updates when you use Claude Code.")
    }

    @Test func anUnknownStatusLeavesOtherToolsUsable() throws {
        let json = #"""
        [
          {"harness": "claude", "name": "Claude Code", "short": "CC", "status": "future_status",
           "windows": [{"id": "seven_day", "label": "Week", "windowMinutes": 10080, "usedPct": 91}]},
          {"harness": "codex", "name": "Codex", "short": "CX", "status": "ok",
           "windows": [{"id": "primary", "label": "5h", "windowMinutes": 300, "usedPct": 42}], "dataAsOf": "2026-10-10T02:58:00Z"}
        ]
        """#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let reports = try decoder.decode([HarnessReport].self, from: Data(json.utf8))
        #expect(reports.first?.status == .unavailable)
        let now = try Date("2026-10-10T03:00:00Z", strategy: .iso8601)
        let segments = Bar.segments(Status.tools(reports: reports, now: now))
        #expect(segments.map(\.text) == ["–", "42%"])
        #expect(segments.map(\.glyph) == [.empty, .lasts])
    }

    @Test func aMalformedCodexWindowMakesCodexUnavailableAndLeavesClaudeCodeIntact() throws {
        let json = #"""
        [
          {"harness": "claude", "name": "Claude Code", "status": "ok", "dataAsOf": "2026-10-10T02:59:00Z",
           "windows": [{"id": "five_hour", "label": "5h", "windowMinutes": 300, "usedPct": 45, "resetsAt": "2026-10-10T05:10:00Z"}]},
          {"harness": "codex", "name": "Codex", "status": "ok", "dataAsOf": "2026-10-10T02:58:00Z",
           "windows": [{"id": "primary", "label": "5h", "windowMinutes": 300.5, "usedPct": 12},
                       {"id": "secondary", "label": "Week", "windowMinutes": 10080, "usedPct": "22"}]}
        ]
        """#
        let reports = try Collector.decode(Data(json.utf8))
        #expect(reports.map(\.harness) == ["claude", "codex"])
        // The bad weekly window is not dropped to show the rest as current: Codex is unavailable.
        #expect(reports[1].status == .unavailable)
        #expect(reports[1].windows.isEmpty)
        #expect(reports[1].message == "Codex sent a reading the app could not read.")
        let now = try Date("2026-10-10T03:00:00Z", strategy: .iso8601)
        let segments = Bar.segments(Status.tools(reports: reports, now: now, lastAttempt: now))
        #expect(segments[0] == BarSegment(tool: .claude, glyph: .lasts, text: "45%"))
        #expect(segments[1] == BarSegment(tool: .codex, glyph: .empty, text: "–"))
    }

    @Test func windowsWithoutALengthAreNotShownAsALimit() throws {
        let json = #"""
        {"harness": "claude", "name": "Claude Code", "status": "ok", "dataAsOf": "2026-10-10T02:59:00Z",
         "windows": [{"id": "spend_limit", "label": "Spend limit", "usedPct": 99}]}
        """#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let report = try decoder.decode(HarnessReport.self, from: Data(json.utf8))
        let now = try Date("2026-10-10T03:00:00Z", strategy: .iso8601)
        #expect(Status.limits(of: report).isEmpty)
        #expect(Status.tools(reports: [report], now: now)[0].data == .notFound(message: "Claude Code reports no 5-hour or weekly limit."))
    }

    @Test func decodesUnlimitedSpendAndExcludesBalancesFromTheHeadline() throws {
        let json = #"""
        {
          "harness": "cursor", "name": "Cursor", "short": "CU", "status": "ok",
          "windows": [
            {"id": "plan", "label": "Plan", "usedPct": 30},
            {"id": "extra", "label": "Extra", "usedPct": null,
             "detail": "$7.50 spent - no limit"},
            {"id": "credits", "label": "Credits", "usedPct": 99,
             "creditBalance": true, "detail": "$0.10/$10.00"}
          ]
        }
        """#
        let report = try JSONDecoder().decode(HarnessReport.self, from: Data(json.utf8))
        #expect(report.worstPct == 30)
        #expect(report.windows[1].usedPct == nil)
        #expect(report.windows[1].detail == "$7.50 spent - no limit")
    }

    @Test func returnsNoHeadlinePercentageForBalancesAlone() throws {
        let json = #"""
        {
          "harness": "cursor", "name": "Cursor", "short": "CU", "status": "ok",
          "windows": [
            {"id": "credits", "label": "Credits", "usedPct": 99, "creditBalance": true}
          ]
        }
        """#
        let report = try JSONDecoder().decode(HarnessReport.self, from: Data(json.utf8))
        #expect(report.worstPct == nil)
    }

    @Test func returnsNoHeadlinePercentageForUnlimitedSpendAlone() throws {
        let json = #"""
        {
          "harness": "cursor", "name": "Cursor", "short": "CU", "status": "ok",
          "windows": [{"id": "extra", "label": "Extra", "usedPct": null}]
        }
        """#
        let report = try JSONDecoder().decode(HarnessReport.self, from: Data(json.utf8))
        #expect(report.worstPct == nil)
    }

    @Test func cappedExtraKeepsItsHeadlineAndWarningStates() throws {
        for pct in [80, 95] {
            let json = """
            {
              "harness": "cursor", "name": "Cursor", "short": "CU", "status": "ok",
              "windows": [
                {"id": "plan", "label": "Plan", "usedPct": 30},
                {"id": "extra", "label": "Extra", "usedPct": \(pct)},
                {"id": "credits", "label": "Credits", "usedPct": 100, "creditBalance": true}
              ]
            }
            """
            let report = try JSONDecoder().decode(HarnessReport.self, from: Data(json.utf8))
            #expect(report.worstPct == Double(pct))
        }
    }
}
