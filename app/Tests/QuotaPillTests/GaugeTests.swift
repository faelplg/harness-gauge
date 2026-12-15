import Foundation
import Testing
@testable import QuotaPill

struct GaugeTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func report(
        _ harness: String = "claude", status: String = "ok", pct: Double? = 62,
        minutesAgo: Double? = 3, staleAge: String? = nil
    ) throws -> HarnessReport {
        var fields: [String: Any] = [
            "harness": harness, "name": harness == "codex" ? "Codex" : "Claude Code",
            "short": harness == "codex" ? "CX" : "CC", "status": status,
            "windows": pct.map { [["id": "five_hour", "label": "5h", "usedPct": $0] as [String: Any]] } ?? [],
        ]
        if let minutesAgo { fields["dataAsOf"] = now.addingTimeInterval(-minutesAgo * 60).timeIntervalSinceReferenceDate }
        if let staleAge { fields["staleAge"] = staleAge }
        return try JSONDecoder().decode(HarnessReport.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    @Test func thresholdsMatchTheAlerts() {
        #expect(GaugeState(pct: 0) == .ok)
        #expect(GaugeState(pct: 79) == .ok)
        #expect(GaugeState(pct: 79.9) == .ok)
        #expect(GaugeState(pct: 80) == .warn)
        #expect(GaugeState(pct: 94) == .warn)
        #expect(GaugeState(pct: 94.9) == .warn)
        #expect(GaugeState(pct: 95) == .critical)
        #expect(GaugeState(pct: 100) == .critical)
    }

    @Test func eachStateHasItsOwnGlyph() {
        #expect(GaugeState.allCases.map(\.glyph) == ["✓", "○", "▲", "■"])
        #expect(Set(GaugeState.allCases.map(\.glyph)).count == GaugeState.allCases.count)
    }

    @Test func rowsShowIntegerPercentAndDataAge() throws {
        let rows = Gauge.rows(reports: [try report(pct: 62.9), try report("codex", pct: 82, minutesAgo: 0)], now: now)
        #expect(rows.map(\.short) == ["CC", "CX"])
        #expect(rows.map(\.text) == ["62% · 3m ago", "82% · just now"])
        #expect(rows.map(\.state) == [.ok, .warn])
        // The age is marked as past, so it does not read as a countdown to a reset.
        #expect(rows.map(\.accessibilityLabel) == ["Claude Code: OK, 62% · 3m ago", "Codex: Warn, 82% · just now"])
    }

    @Test func rowAgesAreMarkedAsPast() {
        #expect(["now", "3m", "2h", "3d"].map(Format.ago) == ["just now", "3m ago", "2h ago", "3d ago"])
    }

    @Test func aRoundedUpPercentNeverShowsTheNextState() throws {
        let row = try #require(Gauge.rows(reports: [try report(pct: 79.6)], now: now).first)
        #expect(row.text == "79% · 3m ago")
        #expect(row.state == .ok)
    }

    @Test func withoutATimestampARowShowsNoPercentage() throws {
        let row = try #require(Gauge.rows(reports: [try report(pct: 62, minutesAgo: nil)], now: now).first)
        #expect(row.state == .stale)
        #expect(row.text == "age unknown")
    }

    @Test func aReadingThatAgesPastAnHourTurnsStaleWithTheLiveClock() throws {
        // Collected fresh (status "ok") 59 minutes after capture, rendered later.
        let reading = try report(pct: 82, minutesAgo: 59)
        #expect(Gauge.rows(reports: [reading], now: now).first?.text == "82% · 59m ago")
        let later = now.addingTimeInterval(60)
        let row = try #require(Gauge.rows(reports: [reading], now: later).first)
        #expect(row.state == .stale)
        #expect(row.text == "stale · 1h ago")
        #expect(Gauge.isStale(reading, now: later))
        #expect(!Gauge.isStale(reading, now: now))
        // The expanded panel reads the same clock: no note while fresh, then the live age.
        #expect(Gauge.freshnessNote(reading, now: now) == nil)
        #expect(Gauge.freshnessNote(reading, now: later) == "Stale (1h old)")
    }

    @Test func staleReadingsShowTheAgeAndNoPercentage() throws {
        let stale = try report(status: "stale", pct: 91, minutesAgo: 3 * 24 * 60, staleAge: "3d")
        let row = try #require(Gauge.rows(reports: [stale], now: now).first)
        #expect(row.state == .stale)
        #expect(row.text == "stale · 3d ago")
        #expect(!row.text.contains("%"))

        let withoutTimestamp = try report(status: "stale", pct: 91, minutesAgo: nil, staleAge: "6h")
        #expect(Gauge.rows(reports: [withoutTimestamp], now: now).first?.text == "stale · 6h ago")

        let withoutAnyAge = try report(status: "stale", pct: 91, minutesAgo: nil)
        let unknown = try #require(Gauge.rows(reports: [withoutAnyAge], now: now).first)
        #expect(unknown.state == .stale)
        #expect(unknown.text == "age unknown")
        #expect(Gauge.freshnessNote(withoutAnyAge, now: now) == "Stale (age unknown)")
    }

    @Test func unknownReadingsAreStaleWithoutAPercentage() throws {
        let rows = Gauge.rows(
            reports: [try report(status: "unavailable", pct: nil), try report("codex", status: "error", pct: nil)],
            now: now
        )
        #expect(rows.map(\.text) == ["–", "!"])
        #expect(rows.map(\.state) == [.stale, .stale])
    }

    @Test func onlyClaudeCodeAndCodexAppear() throws {
        let cursor = try JSONDecoder().decode(HarnessReport.self, from: Data(#"""
        {"harness": "cursor", "name": "Cursor", "short": "CU", "status": "ok",
         "windows": [{"id": "plan", "label": "Plan", "usedPct": 99}]}
        """#.utf8))
        let rows = Gauge.rows(reports: [cursor, try report("codex"), try report()], now: now)
        #expect(rows.map(\.harness) == ["claude", "codex"])
        #expect(Gauge.summary(rows) == .ok)
        #expect(!Gauge.isSupported("cursor") && !Gauge.isSupported("copilot") && !Gauge.isSupported("antigravity"))
    }

    @Test func missingReadingsStillGetARow() {
        #expect(Gauge.rows(reports: [], now: now, isLoading: true).map(\.text) == ["···", "···"])
        #expect(Gauge.rows(reports: [], now: now).map(\.text) == ["–", "–"])
        #expect(Gauge.rows(reports: [], now: now, failure: "boom").map(\.text) == ["!", "!"])
        #expect(Gauge.summary(Gauge.rows(reports: [], now: now)) == .stale)
    }

    @Test func theSummaryIsTheWorstState() throws {
        func summary(_ claude: HarnessReport, _ codex: HarnessReport) -> GaugeState {
            Gauge.summary(Gauge.rows(reports: [claude, codex], now: now))
        }
        let stale = try report("codex", status: "stale", pct: 50, minutesAgo: 120, staleAge: "2h")
        let (ok, warn, critical) = (try report(pct: 10), try report(pct: 85), try report(pct: 99))
        let (codexOK, codexCritical) = (try report("codex", pct: 20), try report("codex", pct: 96))
        #expect(summary(ok, codexOK) == .ok)
        #expect(summary(ok, codexCritical) == .critical)
        #expect(summary(warn, codexCritical) == .critical)
        #expect(summary(warn, codexOK) == .warn)
        // An unknown source outranks OK, but not a known warn or critical.
        #expect(summary(ok, stale) == .stale)
        #expect(summary(warn, stale) == .warn)
        #expect(summary(critical, stale) == .critical)
    }

    @Test func compactAgesAndResetDurations() {
        let ages: [TimeInterval] = [0, 59, 60, 59 * 60, 3600, 23 * 3600 + 59 * 60, 86_400, -60]
        #expect(ages.map { Format.age(now.addingTimeInterval(-$0), now: now) }
            == ["now", "now", "1m", "59m", "1h", "23h", "1d", "now"])
        let resets: [TimeInterval] = [45 * 60, 130 * 60, (3 * 24 + 4) * 3600]
        #expect(resets.map { Format.relative(to: now.addingTimeInterval($0), from: now) } == ["45m", "2h 10m", "3d 4h"])
    }
}
