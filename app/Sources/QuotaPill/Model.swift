import Foundation

enum ReportStatus: String, Decodable {
    case ok, stale, unavailable, error

    init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unavailable
    }
}

struct QuotaWindow: Decodable, Identifiable, Equatable {
    let id: String
    let label: String
    let usedPct: Double?
    let creditBalance: Bool?
    let resetsAt: Date?
    let detail: String?

    /// Credit balances are not quotas: they never warn.
    var state: GaugeState? {
        usedPct.map { creditBalance == true ? .ok : GaugeState(pct: $0) }
    }
}

struct HarnessReport: Decodable, Identifiable, Equatable {
    let harness: String
    let name: String
    let short: String
    let status: ReportStatus
    let plan: String?
    let windows: [QuotaWindow]
    let message: String?
    let dataAsOf: Date?
    let staleAge: String?

    var id: String { harness }

    var worstPct: Double? {
        guard status == .ok else { return nil }
        return windows.filter { $0.creditBalance != true }.compactMap(\.usedPct).max()
    }
}

enum Format {
    /// Whole percent, rounded down so the number never shows a state it has not reached.
    static func pct(_ pct: Double) -> String {
        "\(Int(pct.rounded(.down)))%"
    }

    /// Compact data age, as in src/state.ts: "now", "3m", "2h", "3d".
    static func age(_ date: Date, now: Date = .now) -> String {
        let minutes = max(0, Int((now.timeIntervalSince(date) / 60).rounded(.down)))
        if minutes < 1 { return "now" }
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        return hours < 24 ? "\(hours)h" : "\(hours / 24)d"
    }

    /// A compact age marked as past for the pill row, so it never reads as a
    /// countdown: "just now", "3m ago", "2h ago", "3d ago".
    static func ago(_ age: String) -> String {
        age == "now" ? "just now" : "\(age) ago"
    }

    /// Time until a reset, as in the notifications: "45m", "2h 10m", "3d 4h".
    static func relative(to target: Date, from now: Date = .now) -> String {
        let minutes = max(0, Int((target.timeIntervalSince(now) / 60).rounded(.down)))
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h \(minutes % 60)m" }
        return "\(hours / 24)d \(hours % 24)h"
    }

    static func clock(_ date: Date, relativeTo now: Date = .now) -> String {
        let time = date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        if Calendar.current.isDate(date, inSameDayAs: now) { return time }
        return "\(date.formatted(.dateTime.day(.twoDigits).month(.twoDigits))) \(time)"
    }
}
