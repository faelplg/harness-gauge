import Foundation

/// Quota state of one limit. In slice 3a it follows the plain % (the design's
/// early-window rule): from 80% it runs out before reset, at 100% the limit is
/// reached. The pace forecast replaces the 80% rule in slice 3b.
enum QuotaState: CaseIterable, Sendable {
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

    var id: LimitKind { kind }
    var state: QuotaState { QuotaState(pct: pct) }
}

/// What the app knows about one tool right now.
enum ToolData: Equatable, Sendable {
    /// Before the first reading.
    case loading
    /// A reading no older than `Status.staleAfter`.
    case current([Limit])
    /// The last reading is older than `Status.staleAfter`; its numbers are not current.
    case old([Limit], lastReading: Date?)
    /// The read failed. Old numbers are not kept.
    case error(cause: String, lastAttempt: Date?)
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
        case .current(let limits), .old(let limits, _): limits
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
            found[kind] = Limit(kind: kind, pct: min(100, max(0, pct)), resetsAt: window.resetsAt)
        }
        return found.values.sorted { $0.kind < $1.kind }
    }

    /// One status per tool, always Claude Code then Codex.
    /// - Parameters:
    ///   - failure: Set when the last full refresh failed.
    ///   - lastAttempt: When the last full refresh finished. Until one has, a
    ///     tool without a report is loading; after it, a missing report means
    ///     the refresh found nothing for that tool, never "loading" forever.
    static func tools(
        reports: [HarnessReport], now: Date, failure: String? = nil, lastAttempt: Date? = nil
    ) -> [ToolStatus] {
        Tool.allCases.map { tool in
            ToolStatus(tool: tool, data: data(
                for: tool, report: reports.first { $0.harness == tool.rawValue },
                now: now, failure: failure, lastAttempt: lastAttempt
            ))
        }
    }

    private static func data(
        for tool: Tool, report: HarnessReport?, now: Date, failure: String?, lastAttempt: Date?
    ) -> ToolData {
        guard let report else {
            if let failure { return .error(cause: failure, lastAttempt: lastAttempt) }
            if lastAttempt == nil { return .loading }
            return .notFound(message: "The last refresh returned no \(tool.name) reading.")
        }
        switch report.status {
        case .error:
            return .error(cause: report.message ?? "The collector failed.", lastAttempt: lastAttempt)
        case .unavailable:
            return .notFound(message: report.message)
        case .ok, .stale:
            let limits = limits(of: report)
            guard !limits.isEmpty else {
                return .notFound(message: "\(tool.name) reports no 5-hour or weekly limit.")
            }
            return isOld(report, now: now) ? .old(limits, lastReading: report.dataAsOf) : .current(limits)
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
            case .notFound: BarSegment(tool: status.tool, glyph: .empty, text: "–")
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
                return "\(name), \(limit.kind.phrase), \(Format.pct(limit.pct)) used, \(limit.state.phrase), "
                    + (limit.resetsAt.map { Format.spokenResetsIn($0, now: now) } ?? Format.resetUnknown)
            case .old(_, let lastReading):
                return "\(name), old data" + (lastReading.map { ", last reading \(Format.ago($0, now: now))" } ?? "")
            case .error:
                return "\(name), couldn't read usage"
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

    /// The reason line. 3a makes no pace claim: the % and the time to reset.
    static func reason(_ limit: Limit, now: Date) -> String {
        let head = limit.state == .reached ? "Limit reached" : "\(Format.pct(limit.pct)) used"
        return "\(head) · \(limit.resetsAt.map { Format.resetsIn($0, now: now) } ?? Format.resetUnknown)"
    }

    static func rows(_ status: ToolStatus, now: Date) -> [LimitRowModel] {
        let name = status.tool.name
        switch status.data {
        case .current(let limits):
            return limits.map { limit in
                let value = "\(limit.state.phrase), \(Format.pct(limit.pct)) used, "
                    + (limit.resetsAt.map { Format.spokenResetsIn($0, now: now) } ?? Format.resetUnknown)
                return LimitRowModel(
                    kind: limit.kind, glyph: limit.state.glyph, pctText: Format.pct(limit.pct),
                    reason: reason(limit, now: now), fraction: limit.pct / 100, isOld: false,
                    accessibilityLabel: "\(name), \(limit.kind.phrase)", accessibilityValue: value
                )
            }
        case .old(let limits, let lastReading):
            let age = lastReading.map { "last reading \(Format.ago($0, now: now))" } ?? "age unknown"
            return limits.map { limit in
                LimitRowModel(
                    kind: limit.kind, glyph: .old, pctText: Format.pct(limit.pct),
                    reason: "\(age) · not current", fraction: limit.pct / 100, isOld: true,
                    accessibilityLabel: "\(name), \(limit.kind.phrase)",
                    accessibilityValue: "old data, \(Format.pct(limit.pct)) used, \(age)"
                )
            }
        default:
            return []
        }
    }

    /// "No new reading for 3 days. Numbers below are old, not current."
    static func oldNotice(lastReading: Date?, now: Date) -> String {
        let lead = lastReading.map { "No new reading for \(Format.span(minutes: Format.minutes(from: $0, to: now)))." }
            ?? "No recent reading."
        return "\(lead) Numbers below are old, not current."
    }

    /// The header's freshness line.
    static func updated(lastUpdated: Date?, isLoading: Bool, now: Date) -> String? {
        if isLoading { return lastUpdated == nil ? "Reading usage…" : "Refreshing…" }
        return lastUpdated.map { "Updated \(Format.ago($0, now: now))" }
    }

    static let emptyTitle = "No usage found yet"
    static let emptyBody = "Harness Gauge reads Claude Code and Codex usage on this Mac. Use either one once and it shows up here."
}
