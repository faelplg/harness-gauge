import Foundation
import Testing
@testable import HarnessGauge

/// Builds collector reports the way the JSON arrives.
enum Fixture {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func window(
        _ id: String, minutes: Int?, pct: Double?, resetIn: Double? = 130, pace: [String: Any]? = nil
    ) -> [String: Any] {
        var window: [String: Any] = ["id": id, "label": id]
        if let minutes { window["windowMinutes"] = minutes }
        if let pct { window["usedPct"] = pct }
        if let resetIn { window["resetsAt"] = now.addingTimeInterval(resetIn * 60).timeIntervalSinceReferenceDate }
        if let pace { window["pace"] = pace }
        return window
    }

    static func fiveHour(_ pct: Double, resetIn: Double = 130, pace: [String: Any]? = nil) -> [String: Any] {
        window("five_hour", minutes: 300, pct: pct, resetIn: resetIn, pace: pace)
    }

    static func weekly(_ pct: Double, resetIn: Double = 7320, pace: [String: Any]? = nil) -> [String: Any] {
        window("seven_day", minutes: 10080, pct: pct, resetIn: resetIn, pace: pace)
    }

    /// The collector's pace for a window, as src/pace.ts writes it.
    static func pace(
        _ state: String, basis: String = "pace", projected: Double? = nil, runsOutIn: Double? = nil,
        confirmedIn: Double? = nil, pending: String? = nil
    ) -> [String: Any] {
        var pace: [String: Any] = ["state": state, "basis": basis]
        pace["projectedPct"] = projected ?? NSNull()
        pace["runsOutAt"] = runsOutIn.map { now.addingTimeInterval($0 * 60).timeIntervalSinceReferenceDate } ?? NSNull()
        pace["confirmedRunsOutAt"] = confirmedIn.map { now.addingTimeInterval($0 * 60).timeIntervalSinceReferenceDate } ?? NSNull()
        pace["pending"] = pending ?? NSNull()
        return pace
    }

    static func report(
        _ harness: String = "claude", status: String = "ok", windows: [[String: Any]] = [fiveHour(45), weekly(52)],
        minutesAgo: Double? = 1, message: String? = nil, timedOut: Bool = false
    ) throws -> HarnessReport {
        var fields: [String: Any] = [
            "harness": harness, "name": harness == "codex" ? "Codex" : "Claude Code",
            "short": harness == "codex" ? "CX" : "CC", "status": status, "windows": windows,
        ]
        if let minutesAgo { fields["dataAsOf"] = now.addingTimeInterval(-minutesAgo * 60).timeIntervalSinceReferenceDate }
        if let message { fields["message"] = message }
        if timedOut { fields["timedOut"] = true }
        return try JSONDecoder().decode(HarnessReport.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    /// - Parameter initial: Before the first full refresh has finished.
    static func tools(_ reports: [HarnessReport], initial: Bool = false, failure: String? = nil) -> [ToolStatus] {
        Status.tools(reports: reports, now: now, failure: failure, lastAttempt: initial ? nil : now)
    }
}

struct StatusTests {
    private let now = Fixture.now

    @Test func thePlainRuleSetsTheState() {
        #expect(QuotaState(pct: 0) == .lasts)
        #expect(QuotaState(pct: 79) == .lasts)
        #expect(QuotaState(pct: 79.9) == .lasts)
        #expect(QuotaState(pct: 80) == .runsOut)
        #expect(QuotaState(pct: 99) == .runsOut)
        #expect(QuotaState(pct: 99.9) == .runsOut)
        #expect(QuotaState(pct: 100) == .reached)
    }

    @Test func aLimitIsReachedOnItsFirstReading() throws {
        let tools = Fixture.tools([try Fixture.report(windows: [Fixture.fiveHour(100)])])
        #expect(tools[0].barLimit?.state == .reached)
        #expect(Bar.segments(tools)[0] == BarSegment(tool: .claude, glyph: .reached, text: "100%"))
        let row = try #require(PanelText.rows(tools[0], now: now).first)
        #expect(row.glyph == .reached)
        #expect(row.reason == "Limit reached · resets in 2h 10m")
    }

    @Test func eachStateHasItsOwnGlyph() {
        #expect(QuotaState.allCases.map(\.glyph) == [.lasts, .runsOut, .reached])
        #expect(Set(GlyphKind.allCases).count == 7)
    }

    @Test func aReadingIsOldAfterMoreThanThirtyMinutes() throws {
        let fresh = try Fixture.report(minutesAgo: 29)
        let old = try Fixture.report(minutesAgo: 31)
        #expect(!Status.isOld(fresh, now: now))
        #expect(Status.isOld(old, now: now))
        #expect(!Status.isOld(try Fixture.report(minutesAgo: 30), now: now))
        #expect(Status.isOld(try Fixture.report(minutesAgo: 30.5), now: now))
        #expect(Bar.segments(Fixture.tools([fresh]))[0] == BarSegment(tool: .claude, glyph: .lasts, text: "45%"))
        #expect(Bar.segments(Fixture.tools([old]))[0] == BarSegment(tool: .claude, glyph: .old, text: "–"))
    }

    @Test func aFreshReadingTurnsOldWithTheLiveClock() throws {
        let reading = try Fixture.report(minutesAgo: 29)
        let later = now.addingTimeInterval(2 * 60)
        let tools = Status.tools(reports: [reading], now: later)
        #expect(Bar.segments(tools)[0].glyph == .old)
    }

    @Test func theWindowIsToldApartByItsLengthNotItsPosition() throws {
        // The weekly window comes first and has a 5-hour-looking id: duration decides.
        let report = try Fixture.report("codex", windows: [
            Fixture.window("primary", minutes: 10080, pct: 22, resetIn: 7320),
            Fixture.window("secondary", minutes: 300, pct: 16),
        ])
        let limits = Status.limits(of: report)
        #expect(limits.map(\.kind) == [.fiveHour, .weekly])
        #expect(limits.map(\.pct) == [16, 22])
        #expect(LimitKind(minutes: 300) == .fiveHour)
        #expect(LimitKind(minutes: 10080) == .weekly)
        #expect(LimitKind(minutes: 1440) == nil)
        #expect(LimitKind(minutes: nil) == nil)
    }

    @Test func aWeeklyOnlyAccountShowsItsWeeklyLimitInTheBar() throws {
        let codex = try Fixture.report("codex", windows: [Fixture.window("primary", minutes: 10080, pct: 22, resetIn: 7320)])
        let tools = Fixture.tools([try Fixture.report(), codex])
        let status = tools[1]
        #expect(status.weeklyOnly)
        #expect(!tools[0].weeklyOnly)
        #expect(Bar.segments(tools)[1] == BarSegment(tool: .codex, glyph: .lasts, text: "22%"))
        let rows = PanelText.rows(status, now: now)
        #expect(rows.map(\.kind) == [.weekly])
        #expect(PanelText.weeklyOnlyLine(.codex) == "This Codex account has no 5-hour limit, so the menu bar shows the weekly limit.")
        #expect(Bar.accessibilityValue(tools, now: now).contains("Codex, weekly limit, 22% used, lasts until reset"))
    }

    @Test func toolsAreAlwaysClaudeCodeThenCodex() throws {
        let fixtures: [[HarnessReport]] = [
            [try Fixture.report("codex", windows: [Fixture.fiveHour(99)]), try Fixture.report(windows: [Fixture.fiveHour(5)])],
            [try Fixture.report(windows: [Fixture.fiveHour(100)]), try Fixture.report("codex", windows: [Fixture.fiveHour(1)])],
            [try Fixture.report("codex", status: "error", windows: [], minutesAgo: nil)],
            [],
        ]
        for reports in fixtures {
            let tools = Fixture.tools(reports, initial: reports.isEmpty)
            #expect(tools.map(\.tool) == [.claude, .codex])
            #expect(Bar.segments(tools).map(\.tool) == [.claude, .codex])
        }
    }

    @Test func onlyClaudeCodeAndCodexAppear() throws {
        let cursor = try Fixture.report("cursor", windows: [Fixture.fiveHour(99)])
        let tools = Fixture.tools([cursor, try Fixture.report("codex"), try Fixture.report()])
        #expect(tools.map(\.tool) == [.claude, .codex])
        #expect(Tool.allCases.map(\.name) == ["Claude Code", "Codex"])
    }

    @Test func dataStatesNeverShowAPercentageAsCurrent() throws {
        let stale = try Fixture.report("codex", status: "stale", windows: [Fixture.fiveHour(91)], minutesAgo: 3 * 24 * 60)
        let error = try Fixture.report("codex", status: "error", windows: [], minutesAgo: nil, message: "Boom")
        let missing = try Fixture.report("codex", status: "unavailable", windows: [], minutesAgo: nil, message: "Use Codex once.")
        let noTimestamp = try Fixture.report("codex", windows: [Fixture.fiveHour(91)], minutesAgo: nil)
        for report in [stale, error, missing, noTimestamp] {
            let tools = Fixture.tools([try Fixture.report(), report])
            let segment = Bar.segments(tools)[1]
            #expect(!segment.glyph.isQuotaState)
            #expect(!(segment.text ?? "").contains("%"))
            #expect(!Bar.accessibilityValue(tools, now: now).contains("91"))
        }
        // Loading, and a failed full refresh: no numbers are kept as current.
        for tools in [Fixture.tools([], initial: true), Fixture.tools([], failure: "Collector failed")] {
            #expect(Bar.segments(tools).allSatisfy { !$0.glyph.isQuotaState && !($0.text ?? "").contains("%") })
        }
        #expect(Bar.segments(Fixture.tools([], initial: true)).map(\.glyph) == [.loading, .loading])
        // A failed whole check before any good reading: "No reading yet", not a tool error (§4.7).
        #expect(Bar.segments(Fixture.tools([], failure: "x")).map(\.glyph) == [.empty, .empty])
    }

    @Test func loadingLastsOnlyUntilTheFirstRefreshFinishes() throws {
        // Before any refresh finished: both tools are loading.
        #expect(Status.tools(reports: [], now: now, lastAttempt: nil).map(\.data) == [.loading, .loading])
        // The refresh finished with only Claude Code: Codex is not loading forever.
        let after = Status.tools(reports: [try Fixture.report()], now: now, lastAttempt: now)
        #expect(after[1].data == .notFound(message: "The last refresh returned no Codex reading."))
        #expect(Bar.segments(after)[1] == BarSegment(tool: .codex, glyph: .empty, text: "–"))
        #expect(Bar.accessibilityValue(after, now: now).hasSuffix("Codex, no usage found"))
    }

    @Test func oldRowsKeepTheirLastPercentWithItsAgeOnANeutralMeter() throws {
        let stale = try Fixture.report("codex", status: "stale", windows: [Fixture.fiveHour(62), Fixture.weekly(44)], minutesAgo: 3 * 24 * 60)
        let status = Fixture.tools([stale])[1]
        let rows = PanelText.rows(status, now: now)
        #expect(rows.map(\.pctText) == ["62%", "44%"])
        #expect(rows.allSatisfy { $0.isOld && $0.glyph == .old })
        // The age is shown once, on the tool's data-age line; the rows have no reason line.
        #expect(rows.map(\.reason) == ["", ""])
        #expect(PanelText.dataAge(status, now: now) == "Last reading 3d ago · numbers are old")
        #expect(rows.map(\.accessibilityValue) == ["old data, 62% used", "old data, 44% used"])
        for theme in Theme.all {
            #expect(theme.tint(.old) == theme.neutral)
            #expect(![GlyphKind.lasts, .runsOut, .reached].map(theme.tint).contains(theme.tint(.old)))
        }
    }

    @Test func whenNoToolHasUsageTheBarShowsOnlyTheGauge() throws {
        let tools = Fixture.tools([
            try Fixture.report(status: "unavailable", windows: [], minutesAgo: nil),
            try Fixture.report("codex", status: "unavailable", windows: [], minutesAgo: nil),
        ])
        #expect(Bar.segments(tools) == [BarSegment(tool: nil, glyph: .empty, text: nil)])
        #expect(Bar.accessibilityValue(tools, now: now) == "No Claude Code or Codex usage found yet")
    }

    @Test func noTextShowsAPercentageAbove100() throws {
        #expect([0, 62.9, 79.6, 99.99, 100, 112.5, 400, -3].map(Format.pct) == ["0%", "62%", "79%", "99%", "100%", "100%", "100%", "0%"])
        let tools = Fixture.tools([try Fixture.report(windows: [Fixture.fiveHour(112.5), Fixture.weekly(140)])])
        let texts = Bar.segments(tools).compactMap(\.text)
            + PanelText.rows(tools[0], now: now).flatMap { [$0.pctText, $0.reason, $0.accessibilityValue] }
            + [Bar.accessibilityValue(tools, now: now)]
        for text in texts {
            let numbers = text.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            #expect(!text.contains("%") || numbers.allSatisfy { $0 <= 100 }, "\(text)")
        }
        #expect(PanelText.rows(tools[0], now: now).allSatisfy { $0.fraction <= 1 })
    }

    @Test func theMeterNeverDrawsOutsideItsTrack() {
        #expect(MeterGeometry(fraction: 0.45, width: 200).fill == 90)
        #expect(MeterGeometry(fraction: 1.4, width: 200).fill == 200)
        #expect(MeterGeometry(fraction: -1, width: 200).fill == 0)
        #expect(MeterGeometry(fraction: .nan, width: 200).fill == 0)
    }

    @Test func everyDurationCarriesItsMeaning() {
        let minutes = [0, 45, 65, 130, 24 * 60, 3 * 24 * 60 + 4 * 60]
        #expect(minutes.map(Format.duration) == ["0m", "45m", "1h 05m", "2h 10m", "1d", "3d 4h"])
        #expect(minutes.map(Format.spokenDuration) == ["0 min", "45 min", "1 h 5 min", "2 h 10 min", "1 day", "3 days 4 h"])
        #expect(Format.resetsIn(now.addingTimeInterval(130 * 60), now: now) == "resets in 2h 10m")
        let ages: [TimeInterval] = [0, 59, 60, 31 * 60, 3600, 86_400, 3 * 86_400, -60]
        #expect(ages.map { Format.ago(now.addingTimeInterval(-$0), now: now) }
            == ["just now", "just now", "1 min ago", "31 min ago", "1h ago", "1d ago", "3d ago", "just now"])
        #expect(PanelText.checked(lastAttempt: now.addingTimeInterval(-31 * 60), isRefreshing: false, now: now) == "Checked 31 min ago")
        #expect(PanelText.checked(lastAttempt: nil, isRefreshing: true, now: now) == "Refreshing…")
        #expect(PanelText.checked(lastAttempt: now, isRefreshing: true, now: now) == "Refreshing…")
    }

    @Test func withoutAForecastTheReasonGivesThePlainPercent() throws {
        let tools = Fixture.tools([try Fixture.report(windows: [Fixture.fiveHour(45), Fixture.weekly(85, resetIn: 65)])])
        let reasons = PanelText.rows(tools[0], now: now).map(\.reason)
        #expect(reasons == ["45% used · resets in 2h 10m", "Already at 85% · resets in 1h 05m"])
        #expect(reasons.allSatisfy { !$0.contains("pace") && !$0.contains("runs out in") })
    }

    @Test func aRowWithoutAResetTimeSaysSo() throws {
        let tools = Fixture.tools([try Fixture.report(windows: [
            Fixture.window("five_hour", minutes: 300, pct: 45, resetIn: nil),
            Fixture.window("seven_day", minutes: 10080, pct: 100, resetIn: nil),
        ])])
        let rows = PanelText.rows(tools[0], now: now)
        #expect(rows.map(\.reason) == ["45% used · reset time unknown", "Limit reached · reset time unknown"])
        #expect(rows.map(\.accessibilityValue) == [
            "lasts until reset, 45% used, reset time unknown", "limit reached, 100% used, reset time unknown",
        ])
        #expect(Bar.accessibilityValue(tools, now: now).hasPrefix("Claude Code, 5-hour limit, 45% used, lasts until reset, reset time unknown"))
    }

    @Test func aSourceErrorShowsAPlainCauseNotItsOwnTextAndNoDoctorHint() throws {
        // The source's own error text (an exception) is not plain words: the generic cause shows instead.
        let tools = Fixture.tools([try Fixture.report("codex", status: "error", windows: [], minutesAgo: nil, message: "EACCES: permission denied")])
        #expect(tools[1].data == .error(cause: "Something went wrong while reading. Try Refresh.", lastReading: nil))
        #expect(!Bar.accessibilityValue(tools, now: now).contains("doctor"))
    }
}
