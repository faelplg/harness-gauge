import Foundation

enum ReportStatus: String, Decodable {
    /// unavailable: nothing to read yet. invalid: a reading that cannot be used.
    case ok, stale, unavailable, invalid, error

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
    /// The collector's pace forecast, when it has one for this window.
    let pace: Pace?
}

extension QuotaWindow {
    private enum CodingKeys: String, CodingKey {
        case id, label, usedPct, creditBalance, resetsAt, detail, windowMinutes, pace
    }

    /// A length that is present must be a positive whole number of minutes:
    /// a malformed one (such as 300.5) fails the window, so the report is
    /// invalid. Erased to "unknown", it could leave the other limit shown as
    /// current and alone (AC3). Absent or null is a window of unknown length.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = (try? c.decodeIfPresent(String.self, forKey: .label)) ?? id
        usedPct = try c.decodeIfPresent(Double.self, forKey: .usedPct)
        creditBalance = try? c.decodeIfPresent(Bool.self, forKey: .creditBalance)
        resetsAt = try? c.decodeIfPresent(Date.self, forKey: .resetsAt)
        detail = try? c.decodeIfPresent(String.self, forKey: .detail)
        windowMinutes = try c.decodeIfPresent(Int.self, forKey: .windowMinutes)
        if let windowMinutes, windowMinutes <= 0 {
            throw DecodingError.dataCorruptedError(forKey: .windowMinutes, in: c, debugDescription: "Not a positive length.")
        }
        // A malformed forecast is dropped: the row then follows the plain-% rule.
        pace = try? c.decodeIfPresent(Pace.self, forKey: .pace)
    }
}

/// Decodes an element, or nil when it is malformed, so one bad element does not reject its array.
struct Lossy<Element: Decodable>: Decodable {
    let value: Element?
    /// Why the element was left out, when it was.
    let error: Error?

    init(from decoder: Decoder) throws {
        do {
            value = try Element(from: decoder)
            error = nil
        } catch {
            value = nil
            self.error = error
        }
    }
}

struct HarnessReport: Decodable, Identifiable, Equatable {
    let harness: String
    let name: String
    let status: ReportStatus
    let plan: String?
    let windows: [QuotaWindow]
    let message: String?
    let dataAsOf: Date?
    let readAt: Date?
    let staleAge: String?
    /// Set by the collector on an error report when the source did not answer in time.
    let timedOut: Bool

    var id: String { harness }

    /// The fullest quota window, ignoring credit balances; nil unless the reading is ok.
    var worstPct: Double? {
        guard status == .ok else { return nil }
        return windows.filter { $0.creditBalance != true }.compactMap(\.usedPct).max()
    }
}

extension HarnessReport {
    private enum CodingKeys: String, CodingKey {
        case harness, name, status, plan, windows, message, dataAsOf, readAt, staleAge, timedOut
    }

    /// A malformed window makes the report invalid instead of failing the
    /// whole collector run. It is not skipped: without it the tool could show
    /// the wrong limit, or a weekly-only account, as current (AC3). So does a
    /// "windows" that is not a list, and a 5-hour or weekly window without a
    /// usable % (`isUsable`). Other windows without a % (an unlimited spend)
    /// stay valid.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        harness = try c.decode(String.self, forKey: .harness)
        name = try c.decode(String.self, forKey: .name)
        // Nil when "windows" is there but is not a list; absent or null is no windows.
        let decoded: [QuotaWindow?]?
        do {
            decoded = (try c.decodeIfPresent([Lossy<QuotaWindow>].self, forKey: .windows) ?? []).map(\.value)
        } catch {
            decoded = nil
        }
        let validatesGenericWindows = Tool(rawValue: harness).map { !$0.usesLegacyLimits } ?? false
        let valid = decoded.flatMap { windows in
            let valid = windows.allSatisfy { window in
                guard let window else { return false }
                return Self.isUsable(window, validatesGenericWindows: validatesGenericWindows)
            }
            return valid ? windows.compactMap { $0 } : nil
        }
        let malformed = valid == nil
        status = malformed ? .invalid : try c.decode(ReportStatus.self, forKey: .status)
        plan = try? c.decodeIfPresent(String.self, forKey: .plan)
        windows = valid ?? []
        message = malformed
            ? Self.invalidReading
            : try? c.decodeIfPresent(String.self, forKey: .message)
        dataAsOf = try? c.decodeIfPresent(Date.self, forKey: .dataAsOf)
        readAt = try? c.decodeIfPresent(Date.self, forKey: .readAt)
        staleAge = try? c.decodeIfPresent(String.self, forKey: .staleAge)
        timedOut = (try? c.decodeIfPresent(Bool.self, forKey: .timedOut)) == true
    }

    /// The cause shown for an invalid reading, under the tool's name (design §4.7).
    static let invalidReading = "The last reading couldn't be understood."

    /// A 5-hour or weekly window needs a real %: present, finite and not
    /// negative. Shown clamped, a negative or missing % would read as a current
    /// 0% (AC3). Over 100 stays valid (an exceeded limit, shown as 100%).
    /// Generic tools also validate the % on other windows when present.
    static func isUsable(_ window: QuotaWindow, validatesGenericWindows: Bool = true) -> Bool {
        guard window.creditBalance != true else { return true }
        let requiresPct = LimitKind(minutes: window.windowMinutes) != nil
        guard requiresPct || validatesGenericWindows else { return true }
        guard let pct = window.usedPct else { return !requiresPct }
        return pct.isFinite && pct >= 0
    }
}

/// Every time and percentage the app shows. Each duration is written with its
/// meaning ("resets in …", "… ago"), never bare (AC-G8).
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

    /// Said instead of "resets in …" when the source reports no reset time.
    static let resetUnknown = "reset time unknown"

    /// "resets in 2 h 10 min".
    static func spokenResetsIn(_ date: Date, now: Date) -> String {
        "resets in \(spokenDuration(minutes: minutes(from: now, to: date)))"
    }

    /// How long ago, as the panel writes it (design §4.7): "just now" under
    /// 1 min, "4 min ago" under 1 h, "2h ago" under 24 h (whole hours), then
    /// "3d ago". VoiceOver gets the same with the words spelled out:
    /// "4 minutes ago", "2 hours ago", "3 days ago".
    static func ago(_ date: Date, now: Date, spoken: Bool = false) -> String {
        let minutes = minutes(from: date, to: now)
        if minutes < 1 { return "just now" }
        func unit(_ count: Int, _ short: String, _ word: String) -> String {
            spoken ? "\(count) \(word)\(count == 1 ? "" : "s") ago" : "\(count)\(short) ago"
        }
        if minutes < 60 { return unit(minutes, " min", "minute") }
        let hours = minutes / 60
        if hours < 24 { return unit(hours, "h", "hour") }
        return unit(hours / 24, "d", "day")
    }
}
