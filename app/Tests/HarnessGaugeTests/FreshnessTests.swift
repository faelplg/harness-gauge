import Foundation
import Testing
@testable import HarnessGauge

/// Slice 1 of #34, "data that lies": the header reports the last check, each
/// tool reports the age of its own reading, and old, invalid or failed data is
/// never shown as a current % (design §4.2, §4.7, AC-G9, AC-G10, AC3, AC25).
@MainActor
struct FreshnessTests {
    private let now = Fixture.now

    private func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }

    // MARK: Duration format (§4.7)

    @Test func durationsUseTheSharedAgoFormatAndSpellItOutForVoiceOver() {
        let cases: [(Double, String, String)] = [
            (0, "just now", "just now"),
            (59.0 / 60, "just now", "just now"),
            (1, "1 min ago", "1 minute ago"),
            (4, "4 min ago", "4 minutes ago"),
            (59, "59 min ago", "59 minutes ago"),
            (60, "1h ago", "1 hour ago"),
            (2 * 60 + 59, "2h ago", "2 hours ago"),
            (23 * 60 + 59, "23h ago", "23 hours ago"),
            (24 * 60, "1d ago", "1 day ago"),
            (3 * 24 * 60 + 5 * 60, "3d ago", "3 days ago"),
        ]
        for (minutes, text, spoken) in cases {
            #expect(Format.ago(ago(minutes), now: now) == text)
            #expect(Format.ago(ago(minutes), now: now, spoken: true) == spoken)
        }
    }

    // MARK: Gap a: the header reports the last attempt, never the data age

    @Test func theHeaderSaysRefreshingWhileReadingAndThenWhenItLastChecked() {
        #expect(PanelText.checked(lastAttempt: nil, isRefreshing: true, now: now) == "Refreshing…")
        #expect(PanelText.checked(lastAttempt: ago(10), isRefreshing: true, now: now) == "Refreshing…")
        #expect(PanelText.checked(lastAttempt: nil, isRefreshing: false, now: now) == nil)
        #expect(PanelText.checked(lastAttempt: ago(0), isRefreshing: false, now: now) == "Checked just now")
        #expect(PanelText.checked(lastAttempt: ago(4), isRefreshing: false, now: now) == "Checked 4 min ago")
        #expect(PanelText.checked(lastAttempt: ago(125), isRefreshing: false, now: now) == "Checked 2h ago")
        #expect(PanelText.checked(lastAttempt: ago(4), isRefreshing: false, now: now, spoken: true) == "Checked 4 minutes ago")
    }

    @Test func aFailedRefreshStillCountsAsACheck() async {
        let store = QuotaStore { _ in throw CollectorError.failed("Collector failed") }
        await store.refresh()?.value
        let attempt = try! #require(store.lastAttempt)
        #expect(PanelText.checked(lastAttempt: attempt, isRefreshing: store.isLoading, now: attempt) == "Checked just now")
    }

    // MARK: Gap b: the data age under each tool name

    @Test func aFreshReadingSaysWhenItWasUpdated() throws {
        for (minutes, line) in [(0.0, "Updated just now"), (12, "Updated 12 min ago"), (30, "Updated 30 min ago")] {
            let status = Fixture.tools([try Fixture.report(minutesAgo: minutes)])[0]
            guard case .current = status.data else {
                Issue.record("\(minutes) min should be current, got \(status.data)")
                continue
            }
            #expect(PanelText.dataAge(status, now: now) == line)
            #expect(PanelText.dataAgeGlyph(status) == nil)
        }
        let status = Fixture.tools([try Fixture.report(minutesAgo: 12)])[0]
        #expect(PanelText.dataAge(status, now: now, spoken: true) == "Updated 12 minutes ago")
    }

    @Test func anOldReadingSaysHowOldItIsWithTheOldDataGlyphAndAHatchedMeter() throws {
        let cases: [(Double, String, String)] = [
            (31, "Last reading 31 min ago · numbers are old", "Last reading 31 minutes ago, numbers are old"),
            (3 * 24 * 60, "Last reading 3d ago · numbers are old", "Last reading 3 days ago, numbers are old"),
        ]
        for (minutes, line, spoken) in cases {
            let status = Fixture.tools([try Fixture.report(minutesAgo: minutes)])[0]
            #expect(PanelText.dataAge(status, now: now) == line)
            #expect(PanelText.dataAge(status, now: now, spoken: true) == spoken)
            #expect(PanelText.dataAgeGlyph(status) == .old)
            let rows = PanelText.rows(status, now: now)
            #expect(!rows.isEmpty && rows.allSatisfy { $0.isOld && $0.glyph == .old })
        }
    }

    @Test func anErrorSaysItCouldNotReadAndHowOldTheLastReadingIs() throws {
        let failed = try Fixture.report(status: "error", windows: [], minutesAgo: nil, message: "Boom")
        let withReading = Status.tools(reports: [failed], now: now, lastAttempt: now, lastReadings: ["claude": ago(2 * 60)])[0]
        #expect(PanelText.dataAge(withReading, now: now) == "Couldn't read usage · last reading 2h ago")
        #expect(PanelText.dataAge(withReading, now: now, spoken: true) == "Couldn't read usage, last reading 2 hours ago")
        #expect(PanelText.dataAgeGlyph(withReading) == .error)
        let never = Status.tools(reports: [failed], now: now, lastAttempt: now)[0]
        #expect(PanelText.dataAge(never, now: now) == "Couldn't read usage · no valid reading yet")
    }

    @Test func anErrorWithNoValidReadingEverSaysNoValidReadingYet() throws {
        // §4.7: "(or '· no valid reading yet' when there was never a valid one)", for any per-tool error.
        let invalid = try Fixture.report(status: "invalid", windows: [], minutesAgo: nil, message: "The last reading couldn't be understood.")
        let failed = try Fixture.report("codex", status: "error", windows: [], minutesAgo: nil, message: "Boom")
        let tools = Status.tools(reports: [invalid, failed], now: now, lastAttempt: now)
        #expect(tools.map { PanelText.dataAge($0, now: now) } == [
            "Couldn't read usage · no valid reading yet", "Couldn't read usage · no valid reading yet",
        ])
        #expect(tools.map { PanelText.dataAge($0, now: now, spoken: true) } == [
            "Couldn't read usage, no valid reading yet", "Couldn't read usage, no valid reading yet",
        ])
        #expect(Bar.accessibilityValue(tools, now: now)
            == "Claude Code, couldn't read usage, no valid reading yet. Codex, couldn't read usage, no valid reading yet")
        #expect(tools.map(PanelText.dataAgeGlyph) == [.error, .error])
    }

    @Test func loadingAndNothingFoundHaveNoDataAge() throws {
        let loading = Status.tools(reports: [], now: now)[0]
        let missing = Fixture.tools([try Fixture.report(status: "unavailable", windows: [], minutesAgo: nil)])[0]
        #expect(PanelText.dataAge(loading, now: now) == nil)
        #expect(PanelText.dataAge(missing, now: now) == nil)
    }

    // MARK: Gap c: the menu bar never shows an old, failed or invalid %

    @Test func oldAndFailedDataShowTheirGlyphAndADashInANeutralColour() throws {
        let old = try Fixture.report(windows: [Fixture.fiveHour(91)], minutesAgo: 3 * 24 * 60)
        let failed = try Fixture.report("codex", status: "error", windows: [], minutesAgo: nil, message: "Boom")
        let segments = Bar.segments(Fixture.tools([old, failed]))
        #expect(segments == [
            BarSegment(tool: .claude, glyph: .old, text: "–"),
            BarSegment(tool: .codex, glyph: .error, text: "–"),
        ])
        for theme in Theme.all {
            for segment in segments {
                #expect(theme.tint(segment.glyph) == theme.neutral)
            }
        }
    }

    @Test func anInvalidValueIsTheErrorStateNeverZeroPercentOrEmpty() throws {
        // As the collector reports it (AC23).
        let invalid = try Fixture.report(
            status: "invalid", windows: [], minutesAgo: nil, message: "The last reading couldn't be understood."
        )
        // As a malformed window would reach the app.
        let malformed = try Fixture.report(windows: [Fixture.window("five_hour", minutes: 300, pct: nil)
            .merging(["usedPct": "91"]) { $1 }])
        for report in [invalid, malformed] {
            let tools = Fixture.tools([report, try Fixture.report("codex")])
            let segment = Bar.segments(tools)[0]
            #expect(segment == BarSegment(tool: .claude, glyph: .error, text: "–"))
            #expect(tools[0].data == .error(cause: "The last reading couldn't be understood.", lastReading: nil))
            #expect(PanelText.dataAge(tools[0], now: now) == "Couldn't read usage · no valid reading yet")
            #expect(Bar.accessibilityValue(tools, now: now).hasPrefix("Claude Code, couldn't read usage, no valid reading yet. Codex, "))
            #expect(!Bar.accessibilityValue(tools, now: now).contains("0%"))
            #expect(PanelText.rows(tools[0], now: now).isEmpty)
        }
    }

    // MARK: Gap d: a failed collector run after readings were shown (AC25)

    @Test func aFailedRunAfterReadingsKeepsThemAndShowsThemOldOnceTheyAge() async throws {
        let claude = try Fixture.report(minutesAgo: 1)
        let codex = try Fixture.report("codex", minutesAgo: 2)
        var shouldFail = false
        let store = QuotaStore { _ in
            if shouldFail { throw CollectorError.failed("The collector exited with code 1.") }
            return [claude, codex]
        }
        await store.refresh()?.value
        let shown = Status.tools(
            reports: store.reports, now: now, failure: store.failure,
            lastAttempt: store.lastAttempt, lastReadings: store.lastReadings
        )
        #expect(Bar.segments(shown).map(\.text) == ["45%", "45%"])

        shouldFail = true
        await store.refresh()?.value
        let later = now.addingTimeInterval(2 * 3600)
        let tools = Status.tools(
            reports: store.reports, now: later, failure: store.failure,
            lastAttempt: store.lastAttempt, lastReadings: store.lastReadings
        )
        // The header alone says the check failed; each tool keeps its last good
        // reading, old by now (design §4.7): no error glyph, no current %.
        #expect(Bar.segments(tools) == [
            BarSegment(tool: .claude, glyph: .old, text: "–"),
            BarSegment(tool: .codex, glyph: .old, text: "–"),
        ])
        #expect(tools.allSatisfy { PanelText.rows($0, now: later).allSatisfy(\.isOld) })
        #expect(tools.map { PanelText.dataAge($0, now: later) } == [
            "Last reading 2h ago · numbers are old", "Last reading 2h ago · numbers are old",
        ])
        let value = Bar.accessibilityValue(tools, now: later)
        #expect(!value.contains("%"))
        #expect(value == "Claude Code, old data, last reading 2 hours ago. Codex, old data, last reading 2 hours ago")
    }

    @Test func aSourceErrorAfterReadingsKeepsOnlyTheAgeOfTheLastReading() async throws {
        let good = try Fixture.report(minutesAgo: 1)
        let failed = try Fixture.report(status: "error", windows: [], minutesAgo: nil, message: "Query timed out.")
        var fail = false
        let store = QuotaStore { _ in [fail ? failed : good] }
        await store.refresh()?.value
        fail = true
        await store.refresh()?.value
        let status = Status.tools(
            reports: store.reports, now: now, failure: store.failure,
            lastAttempt: store.lastAttempt, lastReadings: store.lastReadings
        )[0]
        #expect(status.data == .error(cause: "Something went wrong while reading. Try Refresh.", lastReading: good.dataAsOf))
        #expect(Bar.segments([status])[0] == BarSegment(tool: .claude, glyph: .error, text: "–"))
    }

    // MARK: Round 2: what counts as a reading, and the check time

    @Test func aReportWithoutA5HourOrWeeklyLimitIsNotRememberedAsAReading() async throws {
        let noLimits = try Fixture.report(windows: [Fixture.window("spend_limit", minutes: nil, pct: 30)], minutesAgo: 1)
        let empty = try Fixture.report("codex", windows: [], minutesAgo: 1)
        var fail = false
        let store = QuotaStore { _ in
            if fail { throw CollectorError.failed("The collector exited with code 1.") }
            return [noLimits, empty]
        }
        await store.refresh()?.value
        #expect(store.lastReadings.isEmpty)
        fail = true
        await store.refresh()?.value
        let tools = Status.tools(
            reports: store.reports, now: now, failure: store.failure,
            lastAttempt: store.lastAttempt, lastReadings: store.lastReadings
        )
        // Each tool keeps its latest state, "no 5-hour or weekly limit", never a number or an age.
        #expect(tools.map(\.data) == [
            .notFound(message: "Claude Code reports no 5-hour or weekly limit."),
            .notFound(message: "Codex reports no 5-hour or weekly limit."),
        ])
        #expect(tools.map { PanelText.dataAge($0, now: now) } == [nil, nil])
    }

    @Test func everyFailedRefreshMovesTheCheckTime() async throws {
        let store = QuotaStore { _ in throw CollectorError.failed("Collector failed") }
        await store.refresh()?.value
        let first = try #require(store.lastAttempt)
        try await Task.sleep(for: .milliseconds(20))
        await store.refresh()?.value
        let second = try #require(store.lastAttempt)
        #expect(second > first)
    }

    @Test func theEmptyStateNamesTheToolOnce() throws {
        let tools = Fixture.tools([
            try Fixture.report(status: "unavailable", windows: [], minutesAgo: nil,
                               message: "Claude Code recorded an invalid usage percentage. Use Claude Code to refresh it."),
            try Fixture.report("codex", status: "unavailable", windows: [], minutesAgo: nil,
                               message: "No session in the last 8 days."),
        ])
        #expect(tools.map(PanelText.notFoundLine) == [
            "Claude Code recorded an invalid usage percentage. Use Claude Code to refresh it.",
            "Codex: No session in the last 8 days.",
        ])
    }

    // MARK: Round 3: UXbot copy and states (design §4.2, §4.7)

    @Test func oldDataWithNoKnownTimeSaysSo() throws {
        let undated = try Fixture.report(minutesAgo: nil)
        let status = Fixture.tools([undated])[0]
        guard case .old(_, lastReading: nil) = status.data else {
            Issue.record("expected old data with no time, got \(status.data)")
            return
        }
        #expect(PanelText.dataAge(status, now: now) == "Last reading time unknown · numbers are old")
        #expect(PanelText.dataAge(status, now: now, spoken: true) == "Last reading time unknown, numbers are old")
    }

    @Test func aClaudeCodeLimitWithoutAKindIsAnErrorWithItsOwnCause() throws {
        let cause = "The last limit saved doesn't say if it's 5-hour or weekly. Use Claude Code once to refresh it."
        let invalid = try Fixture.report(status: "invalid", windows: [], minutesAgo: nil, message: cause)
        let tools = Status.tools(reports: [invalid], now: now, lastAttempt: now, lastReadings: ["claude": ago(2 * 60)])
        #expect(tools[0].data == .error(cause: cause, lastReading: ago(2 * 60)))
        #expect(PanelText.dataAge(tools[0], now: now) == "Couldn't read usage · last reading 2h ago")
        #expect(Bar.segments(tools)[0] == BarSegment(tool: .claude, glyph: .error, text: "–"))
    }

    @Test func aFailedCheckSaysSoInTheHeaderAndShowsNoInternalCause() throws {
        #expect(PanelText.checked(lastAttempt: ago(1), isRefreshing: false, checkFailed: true, now: now)
            == "Couldn't check usage. Try Refresh.")
        #expect(PanelText.checked(lastAttempt: ago(1), isRefreshing: false, checkFailed: true, now: now, spoken: true)
            == "Couldn't check usage. Try Refresh.")
        // A new check in progress still says so.
        #expect(PanelText.checked(lastAttempt: ago(1), isRefreshing: true, checkFailed: true, now: now) == "Refreshing…")
        let tools = Status.tools(
            reports: [], now: now, failure: "The app could not read the collector output.", lastAttempt: now,
            lastReadings: ["claude": ago(2 * 60)]
        )
        #expect(tools.map(\.data) == [.noReadingYet, .noReadingYet])
    }

    @Test func noDataStateShowsTheWordCollector() throws {
        let failures = ["The app could not read the collector output.", "The collector exited with code 1.",
                        "Cannot locate the collector. Set HARNESS_GAUGE_ROOT to the project root.",
                        "bun not found. Install it with: brew install bun"]
        var texts: [String] = []
        for failure in failures {
            let tools = Status.tools(reports: [], now: now, failure: failure, lastAttempt: now, lastReadings: ["claude": ago(5)])
            texts += [PanelText.checked(lastAttempt: now, isRefreshing: false, checkFailed: true, now: now) ?? ""]
            texts += tools.compactMap { PanelText.dataAge($0, now: now) } + [Bar.accessibilityValue(tools, now: now)]
            texts += tools.compactMap { if case .error(let cause?, _) = $0.data { cause } else { nil } }
        }
        let collectorError = try Fixture.report("codex", status: "error", windows: [], minutesAgo: nil, message: "The collector failed.")
        let tools = Fixture.tools([collectorError])
        texts += tools.compactMap { if case .error(let cause?, _) = $0.data { cause } else { nil } }
        texts += [Bar.accessibilityValue(tools, now: now)]
        #expect(!texts.isEmpty)
        for text in texts {
            #expect(!text.localizedCaseInsensitiveContains("collector"), "\(text)")
            #expect(!text.contains("could not"), "\(text)")
            #expect(!text.contains("bun"), "\(text)")
        }
    }

    // MARK: Round 5: plain causes for a source error, setup problems in the log

    @Test func aSourceThatTimedOutSaysTheCheckTookTooLong() throws {
        let slow = try Fixture.report("codex", status: "error", windows: [], minutesAgo: nil, message: "Query timed out.", timedOut: true)
        let tools = Status.tools(reports: [try Fixture.report(), slow], now: now, failure: nil, lastAttempt: now, lastReadings: ["codex": ago(2 * 60)])
        #expect(tools[1].data == .error(cause: "The check took too long. Try Refresh.", lastReading: ago(2 * 60)))
        #expect(PanelText.dataAge(tools[1], now: now) == "Couldn't read usage · last reading 2h ago")
        // Claude Code is untouched.
        #expect(tools[0].data == .current(Status.limits(of: try Fixture.report()), lastReading: ago(1)))
    }

    @Test func anyOtherSourceErrorSaysSomethingWentWrong() throws {
        // Only the collector's mark makes it a timeout: the same words without it are any other error.
        for message in ["Query timed out.", "Unexpected token", nil] {
            let failed = try Fixture.report("codex", status: "error", windows: [], minutesAgo: nil, message: message)
            #expect(Fixture.tools([failed])[1].data == .error(cause: "Something went wrong while reading. Try Refresh.", lastReading: nil))
        }
    }

    @Test func bunMissingGoesOnlyToTheLog() async throws {
        var logged: [String] = []
        let store = QuotaStore(collect: { _ in throw CollectorError.bunNotFound }, log: { logged.append($0) })
        await store.refresh()?.value
        #expect(logged == ["Harness Gauge: usage check failed: bun not found. Install it with: brew install bun"])
        let tools = Status.tools(
            reports: store.reports, now: now, failure: store.failure, lastAttempt: store.lastAttempt, lastReadings: store.lastReadings
        )
        #expect(tools.map(\.data) == [.noReadingYet, .noReadingYet])
        #expect(PanelText.checked(lastAttempt: now, isRefreshing: false, checkFailed: store.failure != nil, now: now)
            == "Couldn't check usage. Try Refresh.")
    }

    @Test func aToolWithNothingRecordedIsNotFoundNotAnError() throws {
        let nothing = try Fixture.report(
            "codex", status: "unavailable", windows: [], minutesAgo: nil,
            message: "No Codex session in the last 8 days. Use Codex once to record one."
        )
        let tools = Fixture.tools([try Fixture.report(), nothing])
        #expect(tools[1].data == .notFound(message: "No Codex session in the last 8 days. Use Codex once to record one."))
        #expect(Bar.segments(tools)[1] == BarSegment(tool: .codex, glyph: .empty, text: "–"))
    }

    // MARK: Round 6: hints under a tool header vs the fully empty panel

    private struct ClaudeNoUsageCopy: Decodable {
        let adapter: String
        let panel: String

        static func load() throws -> Self {
            let source = URL(fileURLWithPath: #filePath)
            let root = source.deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
            let data = try Data(contentsOf: root.appendingPathComponent("test/fixtures/claude-no-usage-copy.json"))
            return try JSONDecoder().decode(Self.self, from: data)
        }
    }

    private static let claudeNoPlanLimits = "Claude Code reports no plan limits. They exist only on Pro and Max plans."
    private static let codexHint = "No Codex session in the last 8 days. Use Codex once to record one."

    @Test func aHintUnderAToolHeaderDropsTheToolName() throws {
        let copy = try ClaudeNoUsageCopy.load()
        let codex = { (message: String) in
            Fixture.tools([try! Fixture.report(), try! Fixture.report("codex", status: "unavailable", windows: [], minutesAgo: nil, message: message)])[1]
        }
        let claude = { (message: String) in
            Fixture.tools([try! Fixture.report(status: "unavailable", windows: [], minutesAgo: nil, message: message), try! Fixture.report("codex")])[0]
        }
        #expect(PanelText.sectionHint(codex(Self.codexHint)) == "No session in the last 8 days. Use Codex once to record one.")
        #expect(PanelText.sectionHint(claude(copy.adapter)) == copy.panel)
        #expect(PanelText.sectionHint(claude(Self.claudeNoPlanLimits)) == "Reports no plan limits. They exist only on Pro and Max plans.")
        // The app's own hints: a tool missing from the run, a reading without a 5-hour or weekly limit.
        let missing = Fixture.tools([try Fixture.report()])[1]
        #expect(PanelText.sectionHint(missing) == "The last refresh returned no reading.")
        let noLimits = Fixture.tools([try Fixture.report(), try Fixture.report("codex", windows: [Fixture.window("spend_limit", minutes: nil, pct: 30)])])[1]
        #expect(PanelText.sectionHint(noLimits) == "Reports no 5-hour or weekly limit.")
        // Without a hint, the fallback names the tool only where the user acts in it.
        let quiet = Fixture.tools([try Fixture.report(), try Fixture.report("codex", status: "unavailable", windows: [], minutesAgo: nil)])[1]
        #expect(PanelText.sectionHint(quiet) == "Use Codex once and it shows up here.")
        #expect(PanelText.sectionHint(Fixture.tools([try Fixture.report(), try Fixture.report("codex")])[1]) == nil)
    }

    @Test func theFullyEmptyPanelKeepsTheToolNameInEachHint() throws {
        for claudeHint in [try ClaudeNoUsageCopy.load().adapter, Self.claudeNoPlanLimits] {
            let tools = Fixture.tools([
                try Fixture.report(status: "unavailable", windows: [], minutesAgo: nil, message: claudeHint),
                try Fixture.report("codex", status: "unavailable", windows: [], minutesAgo: nil, message: Self.codexHint),
            ])
            // No tool headers here, so each hint names its tool, once.
            #expect(tools.map(PanelText.notFoundLine) == [claudeHint, Self.codexHint])
        }
        let none = Fixture.tools([])
        #expect(none.map(PanelText.notFoundLine) == [
            "The last refresh returned no Claude Code reading.", "The last refresh returned no Codex reading.",
        ])
    }

    @Test func theFirstLoadSaysRefreshingWithTheLoadingStateBelow() {
        let tools = Status.tools(reports: [], now: now, lastAttempt: nil)
        #expect(tools.map(\.data) == [.loading, .loading])
        #expect(PanelText.checked(lastAttempt: nil, isRefreshing: true, now: now) == "Refreshing…")
        #expect(Bar.segments(tools).map(\.glyph) == [.loading, .loading])
    }
}
