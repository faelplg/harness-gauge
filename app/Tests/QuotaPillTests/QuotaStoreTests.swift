import Foundation
import Testing
@testable import QuotaPill

@MainActor
struct QuotaStoreTests {
    @Test func failedFullRefreshClearsTheHeadlineReadings() async throws {
        let report = try reading()
        var shouldFail = false
        let store = QuotaStore { _, _ in
            if shouldFail { try await failCollector() }
            return [report]
        }

        await store.refresh()?.value
        #expect(store.reports.first?.worstPct == 91)

        shouldFail = true
        await store.refresh()?.value
        #expect(store.reports.isEmpty)
        #expect(store.failure == "Collector failed")
        #expect(store.lastUpdated == nil)

        shouldFail = false
        await store.refresh()?.value
        #expect(store.reports.first?.worstPct == 91)
        #expect(store.failure == nil)
    }

    @Test func failedSingleRefreshReplacesItsHeadlinePercentageWithAnError() async throws {
        let claude = try reading()
        let codex = try reading(harness: "codex", name: "Codex", short: "CX")
        var shouldFail = false
        let store = QuotaStore { only, _ in
            if shouldFail { try await failCollector() }
            return only == nil ? [claude, codex] : [claude]
        }

        await store.refresh()?.value
        #expect(store.reports.first?.worstPct == 91)

        shouldFail = true
        await store.refresh(harness: "claude")?.value
        let failed = try #require(store.reports.first(where: { $0.harness == "claude" }))
        #expect(failed.status == .error)
        #expect(failed.worstPct == nil)
        #expect(failed.message == "Collector failed")
        #expect(store.reports.first(where: { $0.harness == "codex" })?.worstPct == 91)

        shouldFail = false
        await store.refresh(harness: "claude")?.value
        #expect(store.reports.first?.worstPct == 91)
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

    private func failCollector() async throws {
        _ = try await Collector.run(
            URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "echo 'Collector failed' >&2; exit 1"]
        )
    }
}
