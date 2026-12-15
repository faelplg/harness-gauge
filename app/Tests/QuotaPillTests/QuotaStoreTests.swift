import Foundation
import Testing
@testable import QuotaPill

@MainActor
struct QuotaStoreTests {
    @Test func failedFullRefreshClearsTheHeadlineReadings() async throws {
        let report = try reading()
        var shouldFail = false
        let store = QuotaStore { _, _ in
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
        #expect(store.lastUpdated == nil)
        #expect(store.lastAttempt != nil)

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
            if shouldFail { throw CollectorError.failed("Collector failed") }
            return only == nil ? [claude, codex] : [claude]
        }

        await store.refresh()?.value
        #expect(store.reports.first?.worstPct == 91)

        shouldFail = true
        await store.refresh(harness: "claude")?.value
        let failed = try #require(store.reports.first(where: { $0.harness == "claude" }))
        #expect(failed.status == .error)
        let segments = Bar.segments(Status.tools(reports: store.reports, now: .now))
        #expect(segments.first == BarSegment(tool: .claude, glyph: .error, text: "–"))
        #expect(failed.message == "Collector failed")
        #expect(store.reports.first(where: { $0.harness == "codex" })?.worstPct == 91)

        shouldFail = false
        await store.refresh(harness: "claude")?.value
        #expect(store.reports.first?.worstPct == 91)
    }

    @Test func lateSingleRefreshFailureKeepsTheNewerFullRefreshReading() async throws {
        let report = try reading()
        let (started, signalStarted) = AsyncStream<Void>.makeStream()
        var finishSingle: CheckedContinuation<[HarnessReport], any Error>?
        let store = QuotaStore { only, _ in
            guard only != nil else { return [report] }
            return try await withCheckedThrowingContinuation { continuation in
                finishSingle = continuation
                signalStarted.finish()
            }
        }

        await store.refresh()?.value
        let single = try #require(store.refresh(harness: "claude"))
        var iterator = started.makeAsyncIterator()
        _ = await iterator.next()
        let finish = try #require(finishSingle)

        await store.refresh()?.value
        finish.resume(throwing: CollectorError.failed("Collector failed"))
        await single.value

        #expect(store.reports.first?.status == .ok)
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
}
