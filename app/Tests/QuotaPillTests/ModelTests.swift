import Foundation
import Testing
@testable import QuotaPill

struct ModelTests {
    @Test func showsTheAgeInTheStaleHeadline() throws {
        let json = #"""
        {
          "harness": "claude", "name": "Claude Code", "short": "CC", "status": "stale",
          "windows": [{"id": "seven_day", "label": "Week", "usedPct": 91}],
          "message": "Updates when you use Claude Code.", "dataAsOf": "2026-10-07T03:00:00Z", "staleAge": "3d"
        }
        """#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let report = try decoder.decode(HarnessReport.self, from: Data(json.utf8))
        let now = try Date("2026-10-10T03:00:00Z", strategy: .iso8601)
        let row = try #require(Gauge.rows(reports: [report], now: now).first)
        #expect(row.state == .stale)
        #expect(row.text == "stale · 3d ago")
        #expect(!row.text.contains("91"))
        #expect(report.windows.first?.usedPct == 91)
        #expect(report.message == "Updates when you use Claude Code.")
    }

    @Test func anUnknownStatusLeavesOtherHeadlinesUsable() throws {
        let json = #"""
        [
          {"harness": "claude", "name": "Claude Code", "short": "CC", "status": "future_status",
           "windows": [{"id": "seven_day", "label": "Week", "usedPct": 91}]},
          {"harness": "codex", "name": "Codex", "short": "CX", "status": "ok",
           "windows": [{"id": "primary", "label": "Week", "usedPct": 42}], "dataAsOf": "2026-10-10T02:58:00Z"}
        ]
        """#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let reports = try decoder.decode([HarnessReport].self, from: Data(json.utf8))
        #expect(reports.first?.status == .unavailable)
        let now = try Date("2026-10-10T03:00:00Z", strategy: .iso8601)
        let rows = Gauge.rows(reports: reports, now: now)
        #expect(rows.map(\.text) == ["–", "42% · 2m ago"])
        #expect(rows.map(\.state) == [.stale, .ok])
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
        #expect(report.windows[1].state == nil)
        #expect(report.windows[2].state == .ok)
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
            #expect(report.windows[1].state == (pct == 80 ? .warn : .critical))
            #expect(report.windows[2].state == .ok)
        }
    }
}
