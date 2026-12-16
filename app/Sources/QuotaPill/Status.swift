import Foundation

/// Quota state of one limit. It comes from the collector's pace forecast
/// (`Pace`); without one, the plain % decides (the design's early-window rule):
/// from 80% it runs out before reset, at 100% the limit is reached.
enum QuotaState: String, CaseIterable, Decodable, Sendable {
    case lasts, runsOut, reached

    static let attentionAt = 80.0
    static let reachedAt = 100.0

    init(pct: Double) {
        self = pct >= Self.reachedAt ? .reached : pct >= Self.attentionAt ? .runsOut : .lasts
    }

    var phrase: String {
        switch self {
        case .lasts: "lasts until reset"
        case .runsOut: "runs out before reset"
        case .reached: "limit reached"
        }
    }

    var glyph: GlyphKind {
        switch self {
        case .lasts: .lasts
        case .runsOut: .runsOut
        case .reached: .reached
        }
    }
}

/// The collector's forecast for one window (src/pace.ts): the state after
/// hysteresis, what it rests on, the projection and the pending change.
struct Pace: Decodable, Equatable, Sendable {
    enum Basis: String, Decodable, Sendable {
        /// A least-squares projection of the recent readings to reset.
        case pace
        /// Too few readings to project: the plain % decides.
        case early
        /// 100% used.
        case limit
    }

    let state: QuotaState
    let basis: Basis
    /// Projected % at reset, uncapped. Only the meter's end mark uses values
    /// over 100; no text ever shows them (AC-G21).
    let projectedPct: Double?
    /// When the latest reading's projection reaches 100%, if it does before reset.
    let runsOutAt: Date?
    /// While a slowdown is pending: the run-out time the attention still shown rests on.
    let confirmedRunsOutAt: Date?
    /// The state the latest reading points to while it waits for a second one.
    let pending: QuotaState?

    init(
        state: QuotaState, basis: Basis, projectedPct: Double? = nil, runsOutAt: Date? = nil,
        confirmedRunsOutAt: Date? = nil, pending: QuotaState? = nil
    ) {
        self.state = state
        self.basis = basis
        self.projectedPct = projectedPct.flatMap { $0.isFinite ? $0 : nil }
        self.runsOutAt = runsOutAt
        self.confirmedRunsOutAt = confirmedRunsOutAt
        self.pending = pending == .reached || pending == state ? nil : pending
    }

    private enum CodingKeys: String, CodingKey {
        case state, basis, projectedPct, runsOutAt, confirmedRunsOutAt, pending
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            state: try c.decode(QuotaState.self, forKey: .state),
            basis: try c.decode(Basis.self, forKey: .basis),
            projectedPct: try? c.decodeIfPresent(Double.self, forKey: .projectedPct),
            runsOutAt: try? c.decodeIfPresent(Date.self, forKey: .runsOutAt),
            confirmedRunsOutAt: try? c.decodeIfPresent(Date.self, forKey: .confirmedRunsOutAt),
            pending: try? c.decodeIfPresent(QuotaState.self, forKey: .pending)
        )
    }
}

/// Which limit a window is, told apart by its length, never by its position.
enum LimitKind: Int, Comparable, Sendable {
    case fiveHour, weekly

    static let fiveHourMinutes = 300
    static let weeklyMinutes = 10080

    init?(minutes: Int?) {
        switch minutes {
        case Self.fiveHourMinutes: self = .fiveHour
        case Self.weeklyMinutes: self = .weekly
        default: return nil
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    /// Row label in the panel.
    var title: String { self == .fiveHour ? "5-hour limit" : "Weekly limit" }
    /// Inside a sentence, as VoiceOver reads it.
    var phrase: String { self == .fiveHour ? "5-hour limit" : "weekly limit" }
}

/// The tools the v1 app shows, always in this order. Anything else the
/// collector returns is ignored.
enum Tool: String, CaseIterable, Identifiable, Sendable {
    case claude, codex

    var id: String { rawValue }

    var name: String { self == .claude ? "Claude Code" : "Codex" }
}

struct Limit: Equatable, Identifiable, Sendable {
    let kind: LimitKind
    /// % used, clamped to 0...100.
    let pct: Double
    let resetsAt: Date?
    /// The collector's forecast; nil when it sent none (no history, no reset time).
    var pace: Pace? = nil

    var id: LimitKind { kind }

    /// The forecast's state. 100% used is reached whatever the forecast says
    /// (a reported fact); without a forecast, the plain % decides.
    var state: QuotaState {
        if pct >= QuotaState.reachedAt { return .reached }
        if let pace, pace.state != .reached { return pace.state }
        return QuotaState(pct: pct)
    }

    /// The projected fraction of the limit at reset, uncapped, from a pace
    /// forecast. The meter decides on its own whether a dashed segment fits
    /// between the fill and it, and draws the end mark whenever it passes 1.
    var projection: Double? {
        guard state != .reached, let pace, pace.basis == .pace, let projected = pace.projectedPct else { return nil }
        return projected / 100
    }
}

/// What the app knows about one tool right now.
enum ToolData: Equatable, Sendable {
    /// Before the first reading.
    case loading
    /// A reading no older than `Status.staleAfter`, taken at `lastReading`.
    case current([Limit], lastReading: Date)
    /// The last reading is older than `Status.staleAfter`; its numbers are not current.
    case old([Limit], lastReading: Date?)
    /// The read failed for this tool, or gave a reading that cannot be used.
    /// Old numbers are not kept, only when the last good reading was. The
    /// cause is a plain sentence for the panel.
    case error(cause: String?, lastReading: Date?)
    /// The whole check failed before this tool ever had a good reading. The
    /// header alone says the check failed (design §4.7); the tool says "No
    /// reading yet". A tool with a good reading shows it, fresh or old.
    case noReadingYet
    /// No usage for this tool on this Mac, with the collector's hint.
    case notFound(message: String?)
}

struct ToolStatus: Equatable, Identifiable, Sendable {
    let tool: Tool
    let data: ToolData

    var id: Tool { tool }

    /// The limits of a current or old reading, 5-hour first.
    var limits: [Limit] {
        switch data {
        case .current(let limits, _), .old(let limits, _): limits
        default: []
        }
    }

    /// The account reports a weekly limit and no 5-hour limit (AC-G23).
    var weeklyOnly: Bool {
        !limits.contains { $0.kind == .fiveHour } && limits.contains { $0.kind == .weekly }
    }

    /// The limit the menu bar shows: the 5-hour limit, or the weekly one when there is none.
    var barLimit: Limit? {
        limits.first { $0.kind == .fiveHour } ?? limits.first { $0.kind == .weekly }
    }
}

enum Status {
    /// A reading is old after more than 30 minutes without a new one. Mirrors
    /// STALE_AFTER_MINUTES in src/collect.ts, applied again with the live clock,
    /// so a reading that ages between collections turns old on screen.
    static let staleAfter: TimeInterval = 30 * 60

    static func isOld(_ report: HarnessReport, now: Date) -> Bool {
        guard report.status != .stale, let asOf = report.dataAsOf else { return true }
        return now.timeIntervalSince(asOf) > staleAfter
    }

    /// The 5-hour and weekly limits of a report, told apart by window length.
    static func limits(of report: HarnessReport) -> [Limit] {
        var found: [LimitKind: Limit] = [:]
        for window in report.windows where window.creditBalance != true {
            guard let kind = LimitKind(minutes: window.windowMinutes), found[kind] == nil,
                  let pct = window.usedPct, pct.isFinite else { continue }
            found[kind] = Limit(kind: kind, pct: min(100, max(0, pct)), resetsAt: window.resetsAt, pace: window.pace)
        }
        return found.values.sorted { $0.kind < $1.kind }
    }

    /// One status per tool, always Claude Code then Codex.
    /// - Parameters:
    ///   - failure: Set when the last full refresh failed.
    ///   - lastAttempt: When the last full refresh finished. Until one has, a
    ///     tool without a report is loading; after it, a missing report means
    ///     the refresh found nothing for that tool, never "loading" forever.
    ///   - lastReadings: When each tool (by harness id) last had a good
    ///     reading, kept across failures so an error can say how old it is.
    static func tools(
        reports: [HarnessReport], now: Date, failure: String? = nil, lastAttempt: Date? = nil,
        lastReadings: [String: Date] = [:]
    ) -> [ToolStatus] {
        Tool.allCases.map { tool in
            ToolStatus(tool: tool, data: data(
                for: tool, report: reports.first { $0.harness == tool.rawValue },
                now: now, failure: failure, lastAttempt: lastAttempt, lastReading: lastReadings[tool.rawValue]
            ))
        }
    }

    private static func data(
        for tool: Tool, report: HarnessReport?, now: Date, failure: String?, lastAttempt: Date?, lastReading: Date?
    ) -> ToolData {
        guard let report else {
            if failure != nil { return .noReadingYet }
            if lastAttempt == nil { return .loading }
            return .notFound(message: "The last refresh returned no \(tool.name) reading.")
        }
        switch report.status {
        case .error:
            // The source's own text is not plain words: it goes to the log (QuotaStore).
            return .error(cause: report.timedOut ? PanelText.timedOutCause : PanelText.sourceErrorCause, lastReading: lastReading)
        case .invalid:
            return .error(cause: report.message ?? HarnessReport.invalidReading, lastReading: lastReading)
        case .unavailable:
            return .notFound(message: report.message)
        case .ok, .stale:
            let limits = limits(of: report)
            guard !limits.isEmpty else {
                return .notFound(message: "\(tool.name) reports no 5-hour or weekly limit.")
            }
            guard !isOld(report, now: now), let asOf = report.dataAsOf else {
                return .old(limits, lastReading: report.dataAsOf)
            }
            return .current(limits, lastReading: asOf)
        }
    }
}

/// One segment of the menu bar item: logo, glyph and %.
struct BarSegment: Equatable, Sendable {
    /// Nil only for the single "nothing found" glyph.
    let tool: Tool?
    let glyph: GlyphKind
    /// "45%" for a current reading, "–" when there is no current number, nil for loading.
    let text: String?
}

enum Bar {
    static let accessibilityLabel = "Harness Gauge, 5-hour limits"

    /// Fixed order, Claude Code then Codex; never reordered by state. When no
    /// tool has any usage, a single gauge glyph.
    static func segments(_ tools: [ToolStatus]) -> [BarSegment] {
        if tools.allSatisfy({ if case .notFound = $0.data { true } else { false } }) {
            return [BarSegment(tool: nil, glyph: .empty, text: nil)]
        }
        return tools.map { status in
            switch status.data {
            case .loading: BarSegment(tool: status.tool, glyph: .loading, text: nil)
            case .current:
                if let limit = status.barLimit {
                    BarSegment(tool: status.tool, glyph: limit.state.glyph, text: Format.pct(limit.pct))
                } else {
                    BarSegment(tool: status.tool, glyph: .empty, text: "–")
                }
            case .old: BarSegment(tool: status.tool, glyph: .old, text: "–")
            case .error: BarSegment(tool: status.tool, glyph: .error, text: "–")
            case .notFound, .noReadingYet: BarSegment(tool: status.tool, glyph: .empty, text: "–")
            }
        }
    }

    /// The item's accessibilityValue: per tool, the full name, the limit shown,
    /// the % and the state, then the time to reset (AC-G15).
    static func accessibilityValue(_ tools: [ToolStatus], now: Date) -> String {
        if tools.allSatisfy({ if case .notFound = $0.data { true } else { false } }) {
            return "No Claude Code or Codex usage found yet"
        }
        return tools.map { status in
            let name = status.tool.name
            switch status.data {
            case .loading:
                return "\(name), loading"
            case .current:
                guard let limit = status.barLimit else { return "\(name), no usage found" }
                let forecast = Forecast.itemPhrase(limit, now: now).map { "\($0), " } ?? ""
                return "\(name), \(limit.kind.phrase), \(Format.pct(limit.pct)) used, \(limit.state.phrase), \(forecast)"
                    + (limit.resetsAt.map { Format.spokenResetsIn($0, now: now) } ?? Format.resetUnknown)
            case .old(_, let lastReading):
                return "\(name), old data" + (lastReading.map { ", last reading \(Format.ago($0, now: now, spoken: true))" } ?? "")
            case .error(_, let lastReading):
                return "\(name), couldn't read usage, "
                    + (lastReading.map { "last reading \(Format.ago($0, now: now, spoken: true))" } ?? "no valid reading yet")
            case .noReadingYet:
                return "\(name), no reading yet"
            case .notFound:
                return "\(name), no usage found"
            }
        }.joined(separator: ". ")
    }
}

/// One limit row in the panel.
struct LimitRowModel: Equatable, Identifiable, Sendable {
    let kind: LimitKind
    let glyph: GlyphKind
    let pctText: String
    let reason: String
    /// Fill of the meter, 0...1.
    let fraction: Double
    /// Projected fraction at reset, uncapped; nil when the meter draws no projection.
    var projection: Double? = nil
    let isOld: Bool
    let accessibilityLabel: String
    let accessibilityValue: String

    var id: LimitKind { kind }
}

enum PanelText {
    static let weeklyOnlyFormat = "This %@ account has no 5-hour limit, so the menu bar shows the weekly limit."

    static func weeklyOnlyLine(_ tool: Tool) -> String {
        String(format: weeklyOnlyFormat, tool.name)
    }

    /// The reason line under a row: why it has its state, and the time to reset.
    static func reason(_ limit: Limit, now: Date) -> String {
        Forecast.reason(limit, now: now).text
    }

    static func rows(_ status: ToolStatus, now: Date) -> [LimitRowModel] {
        let name = status.tool.name
        switch status.data {
        case .current(let limits, _):
            return limits.map { limit in
                let reason = Forecast.reason(limit, now: now)
                return LimitRowModel(
                    kind: limit.kind, glyph: limit.state.glyph, pctText: Format.pct(limit.pct),
                    reason: reason.text, fraction: limit.pct / 100, projection: limit.projection, isOld: false,
                    accessibilityLabel: "\(name), \(limit.kind.phrase)",
                    accessibilityValue: "\(limit.state.phrase), \(Format.pct(limit.pct)) used, \(reason.spoken)"
                )
            }
        case .old(let limits, _):
            // The age is on the tool's data-age line, once; the rows do not repeat it.
            return limits.map { limit in
                LimitRowModel(
                    kind: limit.kind, glyph: .old, pctText: Format.pct(limit.pct),
                    reason: "", fraction: limit.pct / 100, isOld: true,
                    accessibilityLabel: "\(name), \(limit.kind.phrase)",
                    accessibilityValue: "old data, \(Format.pct(limit.pct)) used"
                )
            }
        default:
            return []
        }
    }

    /// The header line (design §4.7): when the app last tried to read usage,
    /// whether it worked or not. It never says how old the numbers are.
    /// "Refreshing…" while reading (the first load too), then "Checked 4 min
    /// ago", or "Couldn't check usage. Try Refresh." when the check failed.
    static func checked(
        lastAttempt: Date?, isRefreshing: Bool, checkFailed: Bool = false, now: Date, spoken: Bool = false
    ) -> String? {
        if isRefreshing { return "Refreshing…" }
        if checkFailed { return checkFailedLine }
        return lastAttempt.map { "Checked \(Format.ago($0, now: now, spoken: spoken))" }
    }

    static let checkFailedLine = "Couldn't check usage. Try Refresh."
    /// Cause lines for a source that failed (design §4.7); its own text goes to the log.
    static let timedOutCause = "The check took too long. Try Refresh."
    static let sourceErrorCause = "Something went wrong while reading. Try Refresh."

    /// The line under a tool's name (design §4.7): the age of its last good
    /// reading. "Updated 12 min ago" (fresh), "Last reading 3d ago · numbers
    /// are old" (old), "Couldn't read usage · last reading 2h ago" (error),
    /// "No reading yet" (the whole check failed before any good reading).
    /// Nil while loading or when nothing was found. VoiceOver gets the same
    /// words with the durations spelled out and a comma for the dot.
    static func dataAge(_ status: ToolStatus, now: Date, spoken: Bool = false) -> String? {
        let separator = spoken ? ", " : " · "
        func ago(_ date: Date) -> String { Format.ago(date, now: now, spoken: spoken) }
        switch status.data {
        case .current(_, let lastReading):
            return "Updated \(ago(lastReading))"
        case .old(_, let lastReading):
            return (lastReading.map { "Last reading \(ago($0))" } ?? "Last reading time unknown") + "\(separator)numbers are old"
        case .error(_, let lastReading):
            return "Couldn't read usage\(separator)" + (lastReading.map { "last reading \(ago($0))" } ?? "no valid reading yet")
        case .noReadingYet:
            return "No reading yet"
        case .loading, .notFound:
            return nil
        }
    }

    /// The glyph before the data-age line: the old-data or error glyph, none when fresh.
    static func dataAgeGlyph(_ status: ToolStatus) -> GlyphKind? {
        switch status.data {
        case .old: .old
        case .error: .error
        default: nil
        }
    }

    /// One tool's hint in the shared empty state, which has no tool headers:
    /// the hint names its tool once. The collector's messages often name it
    /// already.
    static func notFoundLine(_ status: ToolStatus) -> String? {
        guard case .notFound(let message?) = status.data else { return nil }
        return message.contains(status.tool.name) ? message : "\(status.tool.name): \(message)"
    }

    /// A tool's hint under its own header, when the other tool has data. The
    /// header already names the tool, so the first sentence drops it ("No
    /// Codex session…" reads "No session…"). Later sentences keep it, since
    /// they say where the user acts ("Use Codex once…") (design §4.7).
    static func sectionHint(_ status: ToolStatus) -> String? {
        guard case .notFound(let message) = status.data else { return nil }
        let name = status.tool.name
        guard let message else { return "Use \(name) once and it shows up here." }
        let end = message.range(of: ". ")?.lowerBound ?? message.endIndex
        var first = String(message[..<end])
        if first.hasPrefix(name + " ") {
            first.removeFirst(name.count + 1)
            first = first.prefix(1).uppercased() + first.dropFirst()
        } else if let range = first.range(of: " \(name) ") {
            first.replaceSubrange(range, with: " ")
        }
        return first + message[end...]
    }

    static let emptyTitle = "No usage found yet"
    static let emptyBody = "Harness Gauge reads Claude Code and Codex usage on this Mac. Use either one once and it shows up here."
}

/// The words of a forecast: the reason line under a row (`text`) and the same
/// sentence for VoiceOver (`spoken`). A projected % is never written above 99:
/// a projection at or past 100% is always "runs out in ~…" (AC-G21).
enum Forecast {
    struct Reason: Equatable {
        let text: String
        let spoken: String
    }

    static let pendingNote = "Glyph changes if the next reading agrees."
    static let tooEarly = "Too early to project a pace"
    /// Said in attention when there is no run-out time to give (early window, unknown reset).
    static let noEstimate = "no run-out estimate yet"
    /// Said while a slowdown is pending and the run-out time it kept is already behind the clock.
    static let estimatePassed = "earlier run-out estimate has passed"

    static func reason(_ limit: Limit, now: Date) -> Reason {
        let reset = limit.resetsAt.map { Format.resetsIn($0, now: now) } ?? Format.resetUnknown
        let spokenReset = limit.resetsAt.map { Format.spokenResetsIn($0, now: now) } ?? Format.resetUnknown
        let pct = Format.pct(limit.pct)
        if limit.state == .reached { return Reason(text: "Limit reached · \(reset)", spoken: spokenReset) }
        guard let pace = limit.pace else {
            // No forecast from the collector: the plain % alone. VoiceOver already
            // reads the state and the %, so it hears the reset and, in attention,
            // that there is no run-out time.
            if limit.state == .runsOut {
                return Reason(text: "Already at \(pct) · \(reset)", spoken: "\(noEstimate), \(spokenReset)")
            }
            return Reason(text: "\(pct) used · \(reset)", spoken: spokenReset)
        }
        var (head, spokenHead) = outlook(pace, pct: limit.pct, now: now)
        guard let pending = pace.pending else {
            if limit.state == .runsOut, pace.basis != .pace { spokenHead += ", \(noEstimate)" }
            return Reason(text: "\(head) · \(reset)", spoken: "\(spokenHead), \(spokenReset)")
        }
        let lead = pending == .runsOut ? "Pace picked up" : "Pace slowed"
        if pending == .lasts, let confirmed = pace.confirmedRunsOutAt, confirmed <= now {
            // A kept time behind the clock is no countdown: say it has passed.
            head += " (\(estimatePassed))"
            spokenHead += ", \(estimatePassed)"
        } else if pending == .lasts, let confirmed = pace.confirmedRunsOutAt {
            // The attention glyph stays, so its run-out time stays too.
            let minutes = Format.minutes(from: now, to: confirmed)
            head += " (was running out in ~\(Format.duration(minutes: minutes)))"
            spokenHead += ", was running out in about \(Format.spokenDuration(minutes: minutes))"
        } else if pending == .lasts {
            spokenHead += ", \(noEstimate)"
        }
        return Reason(
            text: "\(lead): \(head.prefix(1).lowercased() + head.dropFirst()) · \(reset). \(pendingNote)",
            spoken: "\(lead.lowercased()), \(spokenHead), \(spokenReset), \(pendingNote.dropLast().lowercased())"
        )
    }

    /// What the latest reading says: a projection, or the plain % when too early.
    private static func outlook(_ pace: Pace, pct: Double, now: Date) -> (String, String) {
        let text = Format.pct(pct)
        if pace.basis != .pace {
            let detail = pct >= QuotaState.attentionAt ? "already at \(text)" : "\(text) used"
            return ("\(tooEarly) · \(detail)", tooEarly.lowercased())
        }
        if pace.runsOutAt != nil || (pace.projectedPct ?? 0) >= QuotaState.reachedAt {
            guard let runsOutAt = pace.runsOutAt else {
                return ("At this pace it runs out before reset", "at this pace it runs out before reset")
            }
            let minutes = Format.minutes(from: now, to: runsOutAt)
            return ("At this pace it runs out in ~\(Format.duration(minutes: minutes))",
                    "at this pace it runs out in about \(Format.spokenDuration(minutes: minutes))")
        }
        let byReset = Int(min(99, max(0, (pace.projectedPct ?? pct).rounded())))
        return ("At this pace ~\(byReset)% by reset", "at this pace about \(byReset)% by reset")
    }

    /// The extra words the menu bar item's VoiceOver value carries: in
    /// attention, the run-out time, or that there is none yet; and any
    /// pending change.
    static func itemPhrase(_ limit: Limit, now: Date) -> String? {
        guard limit.state != .reached else { return nil }
        guard let pace = limit.pace else { return limit.state == .runsOut ? noEstimate : nil }
        if pace.pending == .runsOut {
            return "pace picked up, " + (pace.runsOutAt.map { "runs out in about \(spoken($0, now: now)) if the next reading agrees" }
                ?? "\(noEstimate), glyph changes if the next reading agrees")
        }
        guard limit.state == .runsOut else { return nil }
        let estimate = (pace.pending == .lasts ? pace.confirmedRunsOutAt : pace.runsOutAt)
            .map { pace.pending == .lasts && $0 <= now ? estimatePassed : "runs out in about \(spoken($0, now: now))" }
            ?? (pace.basis == .pace || pace.pending == .lasts ? noEstimate : "\(tooEarly.lowercased()), \(noEstimate)")
        if pace.pending == .lasts { return "\(estimate), pace slowed, glyph changes if the next reading agrees" }
        return estimate
    }

    private static func spoken(_ date: Date, now: Date) -> String {
        Format.spokenDuration(minutes: Format.minutes(from: now, to: date))
    }
}
