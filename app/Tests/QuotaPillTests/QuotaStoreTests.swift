import Foundation
import Testing
@testable import QuotaPill

@MainActor
struct QuotaStoreTests {
    @Test func failedFullRefreshClearsTheHeadlineReadings() async throws {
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
        #expect(store.reports.isEmpty)
        #expect(store.failure == "Collector failed")
        let segments = Bar.segments(Status.tools(reports: store.reports, now: .now, failure: store.failure))
        #expect(segments.map(\.glyph) == [.error, .error])
        #expect(segments.allSatisfy { !($0.text ?? "").contains("%") })
        #expect(store.lastAttempt != nil)

        shouldFail = false
        await store.refresh()?.value
        #expect(store.reports.first?.worstPct == 91)
        #expect(store.failure == nil)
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
