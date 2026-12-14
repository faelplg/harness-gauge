import Foundation

/// The four reading states. Mirrors THRESHOLDS and GaugeState in src/state.ts,
/// so the pill and the notifications agree.
///
/// Cases are ordered by urgency for the summary glyph: a known critical or
/// warn reading outranks an unknown one, and an unknown reading outranks OK,
/// because the pill cannot claim everything is fine while a source is blind.
enum GaugeState: Int, Comparable, CaseIterable, Sendable {
    case ok, stale, warn, critical

    static let warnAt = 80.0
    static let criticalAt = 95.0

    init(pct: Double) {
        self = pct >= Self.criticalAt ? .critical : pct >= Self.warnAt ? .warn : .ok
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var glyph: String {
        switch self {
        case .ok: "✓"
        case .warn: "▲"
        case .critical: "■"
        case .stale: "○"
        }
    }

    var label: String {
        switch self {
        case .ok: "OK"
        case .warn: "Warn"
        case .critical: "Critical"
        case .stale: "Stale or unknown"
        }
    }

    /// Colour of the glyph and progress bar. The row text stays neutral, so
    /// colour never carries meaning alone.
    var tint: RGB {
        switch self {
        case .ok: Palette.steel
        case .warn: Palette.amber
        case .critical: Palette.red
        case .stale: Palette.dimmed
        }
    }

    /// Colour of the row text.
    var textColor: RGB { self == .stale ? Palette.dimmed : Palette.text }
}

/// One harness row in the pill, such as `CC ✓ 62% · 3m`.
struct GaugeRow: Identifiable, Equatable, Sendable {
    let harness: String
    let short: String
    let name: String
    let state: GaugeState
    let text: String

    var id: String { harness }

    var accessibilityLabel: String { "\(name): \(state.label), \(text)" }
}

enum Gauge {
    /// The harnesses the v1 pill shows, in order. Anything else the collector
    /// returns is ignored.
    static let harnesses: [(id: String, short: String, name: String)] = [
        ("claude", "CC", "Claude Code"),
        ("codex", "CX", "Codex"),
    ]

    /// Mirrors STALE_AFTER_HOURS in src/collect.ts, applied again with the live
    /// clock, so a reading that ages between collections turns stale on screen.
    static let staleAfter: TimeInterval = 3600

    static func isSupported(_ harness: String) -> Bool {
        harnesses.contains { $0.id == harness }
    }

    /// Always one row per supported harness, even before the first reading.
    /// - Parameter failure: Set when the last full refresh failed.
    static func rows(
        reports: [HarnessReport], now: Date,
        isLoading: Bool = false, failure: String? = nil
    ) -> [GaugeRow] {
        harnesses.map { harness in
            guard let report = reports.first(where: { $0.harness == harness.id }) else {
                let text = failure != nil ? "!" : isLoading ? "···" : "–"
                return GaugeRow(harness: harness.id, short: harness.short, name: harness.name, state: .stale, text: text)
            }
            let (state, text) = reading(report, now: now)
            return GaugeRow(harness: harness.id, short: harness.short, name: harness.name, state: state, text: text)
        }
    }

    /// Whether the report's data is older than `staleAfter` at `now`, or has no timestamp.
    static func isStale(_ report: HarnessReport, now: Date) -> Bool {
        guard report.status != .stale, let asOf = report.dataAsOf else { return true }
        return now.timeIntervalSince(asOf) >= staleAfter
    }

    static func reading(_ report: HarnessReport, now: Date) -> (GaugeState, String) {
        switch report.status {
        case .error:
            return (.stale, "!")
        case .unavailable:
            return (.stale, "–")
        case .stale:
            let age = report.dataAsOf.map { Format.age($0, now: now) } ?? report.staleAge
            return (.stale, age.map { "stale · \($0)" } ?? "stale")
        case .ok:
            guard let pct = report.worstPct else { return (.stale, "–") }
            // Without a timestamp the age cannot be shown, so the % is not either.
            guard let asOf = report.dataAsOf else { return (.stale, "age unknown") }
            let age = Format.age(asOf, now: now)
            if isStale(report, now: now) { return (.stale, "stale · \(age)") }
            return (GaugeState(pct: pct), "\(Format.pct(pct)) · \(age)")
        }
    }

    /// The worst state across rows; unknown when there are none.
    static func summary(_ rows: [GaugeRow]) -> GaugeState {
        rows.map(\.state).max() ?? .stale
    }
}
