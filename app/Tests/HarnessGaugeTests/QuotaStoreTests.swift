import Foundation
import Testing
@testable import HarnessGauge

@MainActor
struct QuotaStoreTests {
    @Test func failedFullRefreshNeverShowsAReadingWithoutALimitAsAPercent() async throws {
        let report = try reading()
        var shouldFail = false
        let store = QuotaStore { _ in
            if shouldFail { throw CollectorError.failed("Collector failed") }
            return [report]
        }

        await store.refresh()?.value
        #expect(store.reports.first?.worstPct == 91)

        shouldFail = true
        await store.refresh()?.value
        // The failed check keeps the latest state: this reading has no 5-hour or
        // weekly limit, so it shows no number, before the failure or after it.
        #expect(store.reports == [report])
        #expect(store.failure == "Collector failed")
        let segments = Bar.segments(Status.tools(reports: store.reports, now: .now, failure: store.failure))
        #expect(segments.map(\.glyph) == [.empty, .empty])
        #expect(segments.allSatisfy { !($0.text ?? "").contains("%") })
        #expect(store.lastAttempt != nil)

        shouldFail = false
        await store.refresh()?.value
        #expect(store.reports.first?.worstPct == 91)
        #expect(store.failure == nil)
    }

    @Test func aSourceErrorReportIsLoggedWithItsToolAndMessage() async throws {
        let failed = try JSONDecoder().decode(HarnessReport.self, from: Data(#"""
        {"harness": "codex", "name": "Codex", "status": "error", "windows": [], "message": "Query timed out."}
        """#.utf8))
        let invalid = try JSONDecoder().decode(HarnessReport.self, from: Data(#"""
        {"harness": "claude", "name": "Claude Code", "status": "invalid", "windows": [],
         "message": "The last reading couldn't be understood."}
        """#.utf8))
        var logged: [String] = []
        let store = QuotaStore(collect: { _ in [invalid, failed] }, log: { logged.append($0) })
        await store.refresh()?.value
        // The panel hides it; the log keeps the cause. Only error reports, only their tool and message.
        #expect(logged == ["Harness Gauge: Codex usage read failed: Query timed out."])
    }

    @Test func aFailedCheckIsLogged() async throws {
        var logged: [String] = []
        let store = QuotaStore(collect: { _ in throw CollectorError.failed("The collector exited with code 1.") }, log: { logged.append($0) })
        await store.refresh()?.value
        #expect(logged == ["Harness Gauge: usage check failed: The collector exited with code 1."])
    }

    private func reading(
        harness: String = "claude", name: String = "Claude Code", short: String = "CC"
    ) throws -> HarnessReport {
        let json = """
        {
          "harness": "\(harness)", "name": "\(name)", "short": "\(short)", "status": "ok",
          "windows": [{"id": "week", "label": "Week", "usedPct": 91}]
        }
        """
        return try JSONDecoder().decode(HarnessReport.self, from: Data(json.utf8))
    }
}
