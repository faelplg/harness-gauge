import Foundation
import Testing
@testable import HarnessGauge

struct GenericWindowTests {
    private let now = Fixture.now
    private let reset = Fixture.now.addingTimeInterval(86400)
    private let monthly = #"{"id":"premium_interactions","label":"AI credits (month)","usedPct":80}"#
    private let monthlyExtra = #"{"id":"extra","label":"Extra (month)","usedPct":12}"#
    private let unlimitedExtra = #"{"id":"extra","label":"Extra","usedPct":null,"detail":"$4 spent - no limit"}"#

    private func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-60 * minutes) }

    private func report(
        _ tool: Tool, windows: [String], status: String = "ok",
        readAt: Date? = nil, dataAsOf: Date? = nil
    ) throws -> HarnessReport {
        var fields = [
            #""harness":"\#(tool.rawValue)""#, #""name":"\#(tool.name)""#,
            #""status":"\#(status)""#, #""windows":[\#(windows.joined(separator: ","))]"#,
        ]
        if let readAt { fields.append(#""readAt":"\#(readAt.ISO8601Format())""#) }
        if let dataAsOf { fields.append(#""dataAsOf":"\#(dataAsOf.ISO8601Format())""#) }
        let reports = try Collector.decode(Data(("[{" + fields.joined(separator: ",") + "}]").utf8))
        return try #require(reports.first)
    }

    private func status(_ report: HarnessReport) throws -> ToolStatus {
        try #require(Fixture.tools([report]).first { $0.tool.rawValue == report.harness })
    }

    @Test func copilotKeepsMonthlyLabelsAndOnlyAppearsWhenReported() throws {
        let copilot = try report(.copilot, windows: [monthly, monthlyExtra], readAt: ago(5))
        let tools = Fixture.tools([copilot])
        #expect(tools.map { $0.tool.name } == ["Claude Code", "Codex", "Copilot"])
        let shown = try #require(tools.last)
        #expect(shown.limits.map(\.id) == ["premium_interactions", "extra"])
        #expect(shown.limits.map(\.label) == ["AI credits (month)", "Extra (month)"])
        #expect(shown.limits.allSatisfy { $0.windowMinutes == nil })
        #expect(shown.barLimit?.id == "premium_interactions")
        #expect(shown.barLimit?.state == .runsOut)
        #expect(Fixture.tools([]).map(\.tool) == [.claude, .codex])
        let exhausted = monthly.replacingOccurrences(of: "80", with: "100")
        let overage = try status(report(.copilot, windows: [exhausted, monthlyExtra], readAt: ago(5)))
        #expect(overage.barLimit?.id == "extra")
    }

    @Test(arguments: [0, 50, 100])
    func grokBuildKeepsCreditsButNeverUsesThemAsTheHeadline(creditPct: Int) throws {
        let credits = #"{"id":"credits","label":"Credits","usedPct":\#(creditPct),"creditBalance":true}"#
        let below = #"{"id":"plan","label":"Plan","usedPct":79}"#
        let reached = #"{"id":"plan","label":"Plan","usedPct":101}"#
        let included = try status(report(.cursor, windows: [credits, below, unlimitedExtra], readAt: ago(5)))
        #expect(included.tool.name == "Grok Build")
        #expect(included.limits.map(\.id) == ["credits", "plan", "extra"])
        #expect(included.limits.map(\.label) == ["Credits", "Plan", "Extra"])
        #expect(included.limits.first?.creditBalance == true)
        #expect(included.limits.first?.pct == Double(creditPct))
        #expect(included.barLimit?.id == "plan")
        #expect(included.barLimit?.state == .lasts)

        let exhausted = try status(report(.cursor, windows: [reached, credits, unlimitedExtra], readAt: ago(5)))
        #expect(exhausted.limits.first?.pct == 100)
        #expect(exhausted.limits.first?.state == .reached)
        let headline = try #require(exhausted.barLimit)
        #expect(headline.id == "extra")
        #expect(headline.pct == nil)
        #expect(headline.detail == "$4 spent - no limit")
        #expect(headline.state == .lasts)

        let extraOnly = try status(report(.cursor, windows: [credits, unlimitedExtra], readAt: ago(5)))
        #expect(extraOnly.barLimit?.id == "extra")
        let creditsOnly = try status(report(.cursor, windows: [credits], readAt: ago(5)))
        #expect(creditsOnly.barLimit == nil)
        let noExtra = try status(report(.cursor, windows: [credits, reached], readAt: ago(5)))
        #expect(noExtra.barLimit?.id == "plan")
    }

    @Test func genericWindowsKeepDurationResetAndPaceWhileUsingPlainPercent() throws {
        let windows = [#"""
            {"id":"week","label":"Week","windowMinutes":10080,"usedPct":10,"resetsAt":"\#(reset.ISO8601Format())",
             "pace":{"state":"runsOut","basis":"pace","projectedPct":120}},
            {"id":"plan","label":"Plan","windowMinutes":10080,"usedPct":22}
            """#]
        let shown = try status(report(.cursor, windows: windows, readAt: ago(5)))
        #expect(shown.limits.map(\.id) == ["week", "plan"])
        let week = try #require(shown.barLimit)
        #expect(week.windowMinutes == 10080)
        #expect(week.resetsAt == reset)
        #expect(week.pace?.state == .runsOut)
        #expect(week.state == .lasts)
        #expect(!shown.weeklyOnly)
    }

    @Test func aNegativeGenericPercentageMakesTheReadingInvalid() throws {
        let bad = #"{"id":"plan","label":"Plan","usedPct":-1}"#
        let shown = try status(report(.cursor, windows: [bad, unlimitedExtra], readAt: ago(5)))
        #expect(shown.data == .error(cause: HarnessReport.invalidReading, lastReading: nil))
    }

    @Test(arguments: [Tool.copilot, .cursor])
    func genericFreshnessUsesTheEffectiveReadingTime(tool: Tool) throws {
        let windows = tool == .copilot ? [monthly] : [unlimitedExtra]
        for minutes in [5.0, 30, 31] {
            let shown = try status(report(tool, windows: windows, readAt: ago(minutes)))
            let expected: ToolData = minutes > 30
                ? .old(shown.limits, lastReading: ago(minutes))
                : .current(shown.limits, lastReading: ago(minutes))
            #expect(!shown.limits.isEmpty)
            #expect(shown.data == expected)
        }
        let undated = try status(report(tool, windows: windows))
        #expect(undated.data == .old(undated.limits, lastReading: nil))
        let dated = try status(report(tool, windows: windows, readAt: ago(5), dataAsOf: ago(31)))
        #expect(dated.data == .old(dated.limits, lastReading: ago(31)))
        let stale = try status(report(tool, windows: windows, status: "stale", readAt: ago(5)))
        #expect(stale.data == .old(stale.limits, lastReading: ago(5)))
    }

    @Test(arguments: [Tool.claude, .codex])
    func legacyFreshnessStillRequiresDataAsOf(tool: Tool) throws {
        let windows = [#"{"id":"five_hour","label":"Session","windowMinutes":300,"usedPct":45}"#]
        let shown = try status(report(tool, windows: windows, readAt: ago(5)))
        #expect(shown.data == .old(shown.limits, lastReading: nil))
        #expect(shown.barLimit?.title == "5-hour limit")
    }

    @MainActor @Test func aFailedReadKeepsTheLastEffectiveReadingTime() async throws {
        let copilot = try report(.copilot, windows: [monthly], readAt: ago(5))
        let cursor = try report(.cursor, windows: [unlimitedExtra], readAt: ago(1), dataAsOf: ago(10))
        let empty = try report(.claude, windows: [], dataAsOf: ago(1))
        let emptyCursor = try report(.cursor, windows: [], readAt: ago(1))
        #expect(try status(emptyCursor).data == .current([], lastReading: ago(1)))
        let failed = try report(.copilot, windows: [], status: "error")
        var reports = [copilot, emptyCursor, empty]
        let store = QuotaStore(collect: { _ in reports }, log: { _ in })
        await store.refresh()?.value
        #expect(store.lastReadings == ["copilot": ago(5)])
        reports = [cursor]
        await store.refresh()?.value
        #expect(store.lastReadings == ["copilot": ago(5), "cursor": ago(10)])
        reports = [failed]
        await store.refresh()?.value
        let shown = Status.tools(reports: store.reports, now: now, lastReadings: store.lastReadings)
        #expect(shown.last?.data == .error(cause: PanelText.sourceErrorCause, lastReading: ago(5)))
    }
}
