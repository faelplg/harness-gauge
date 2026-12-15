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
    /// Length of the window in minutes (300, 10080), when the source reports it.
    let windowMinutes: Int?
}

struct HarnessReport: Decodable, Identifiable, Equatable {
    let harness: String
    let name: String
    let status: ReportStatus
    let plan: String?
    let windows: [QuotaWindow]
    let message: String?
    let dataAsOf: Date?
    let staleAge: String?

    var id: String { harness }

    /// The fullest quota window, ignoring credit balances; nil unless the reading is ok.
    var worstPct: Double? {
        guard status == .ok else { return nil }
        return windows.filter { $0.creditBalance != true }.compactMap(\.usedPct).max()
    }
}

/// Every time and percentage the app shows. Each duration is written with its
/// meaning ("resets in …", "… ago", "for …"), never bare (AC-G8).
enum Format {
    /// Whole percent, capped at 100 and rounded down, so the number never shows
    /// a state it has not reached and never reads above 100%.
    static func pct(_ pct: Double) -> String {
        "\(Int(min(100, max(0, pct)).rounded(.down)))%"
    }

    /// Whole minutes from `from` to `to`, never negative.
    static func minutes(from: Date, to: Date) -> Int {
        max(0, Int((to.timeIntervalSince(from) / 60).rounded(.down)))
    }

    /// Compact duration for reset times: "45m", "2h 05m", "3d 4h", "3d".
    static func duration(minutes: Int) -> String {
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h " + String(format: "%02dm", minutes % 60) }
        return hours % 24 == 0 ? "\(hours / 24)d" : "\(hours / 24)d \(hours % 24)h"
    }

    /// The same duration for VoiceOver: "45 min", "2 h 5 min", "3 days 4 h", "1 day".
    static func spokenDuration(minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        if hours < 24 { return minutes % 60 == 0 ? "\(hours) h" : "\(hours) h \(minutes % 60) min" }
        let days = hours / 24
        let dayText = days == 1 ? "1 day" : "\(days) days"
        return hours % 24 == 0 ? dayText : "\(dayText) \(hours % 24) h"
    }

    /// "resets in 2h 10m".
    static func resetsIn(_ date: Date, now: Date) -> String {
        "resets in \(duration(minutes: minutes(from: now, to: date)))"
    }

    /// "resets in 2 h 10 min".
    static func spokenResetsIn(_ date: Date, now: Date) -> String {
        "resets in \(spokenDuration(minutes: minutes(from: now, to: date)))"
    }

    /// A length of past time: "31 min", "2 h", "1 day", "3 days".
    static func span(minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours) h" }
        let days = hours / 24
        return days == 1 ? "1 day" : "\(days) days"
    }

    /// "just now", "31 min ago", "2 h ago", "3 days ago".
    static func ago(_ date: Date, now: Date) -> String {
        let minutes = minutes(from: date, to: now)
        return minutes < 1 ? "just now" : "\(span(minutes: minutes)) ago"
    }
}
