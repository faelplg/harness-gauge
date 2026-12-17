import AppKit
import SwiftUI

let panelWidth: CGFloat = 352
let panelRadius: CGFloat = 12

/// Focus identity of a limit row.
private func rowID(_ tool: Tool, _ kind: LimitKind) -> String { "\(tool.rawValue)-\(kind.rawValue)" }

/// What the live panel needs besides the store: the theme of the menu bar item,
/// a counter that moves focus into the panel each time it opens, and whether
/// the focus ring is shown (AC-G14: after a click, only once the keyboard is used).
@MainActor @Observable
final class PanelModel {
    var theme = Theme(appearance: .light, increaseContrast: false)
    var openCount = 0
    var showsFocusRing = true
}

/// A plain key, not `@Entry`: the macro plugin ships with Xcode only, and the
/// Homebrew formula builds with the Command Line Tools.
private struct ShowsFocusRingKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// False after a pointer open until Tab or an arrow key: focus still moves,
    /// but no control draws its ring.
    var showsFocusRing: Bool {
        get { self[ShowsFocusRingKey.self] }
        set { self[ShowsFocusRingKey.self] = newValue }
    }
}

/// The live panel: reads the store and the clock, and draws `PanelContent`.
struct PanelView: View {
    let store: QuotaStore
    let model: PanelModel
    let onSize: (CGSize) -> Void

    var body: some View {
        // Ages are shown in minutes, so a coarse tick is enough.
        TimelineView(.periodic(from: .now, by: 30)) { context in
            PanelContent(
                tools: Status.tools(
                    reports: store.reports, now: context.date,
                    failure: store.failure, lastAttempt: store.lastAttempt, lastReadings: store.lastReadings
                ),
                lastAttempt: store.lastAttempt,
                checkFailed: store.failure != nil,
                now: context.date,
                theme: model.theme,
                isRefreshing: store.isLoading,
                focusTrigger: model.openCount,
                onRefresh: { store.refresh(force: true) }
            )
        }
        .environment(\.showsFocusRing, model.showsFocusRing)
        .fixedSize()
        .onGeometryChange(for: CGSize.self, of: \.size) { onSize($0) }
    }
}

/// The panel for given readings. Opaque `--lw-night` or `--lw-paper`; no
/// material, translucency or vibrancy (AC-G20). Shared by the live panel and
/// the captures.
struct PanelContent: View {
    let tools: [ToolStatus]
    /// When the app last tried to read usage; the header reports it (§4.7).
    let lastAttempt: Date?
    /// The last check failed as a whole; the header says so instead of its time.
    var checkFailed = false
    let now: Date
    let theme: Theme
    var isRefreshing = false
    var focusTrigger = 0
    var animated = true
    var onRefresh: () -> Void = {}

    enum Focus: Hashable { case refresh, row(String) }
    @FocusState private var focus: Focus?

    private var nothingFound: Bool {
        tools.allSatisfy { if case .notFound = $0.data { true } else { false } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if nothingFound {
                emptyState
            } else {
                ForEach(tools) { status in
                    divider
                    ToolSection(status: status, now: now, theme: theme, animated: animated, focus: $focus, focusValue: { .row($0) })
                }
                divider
                legend
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(width: panelWidth, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: panelRadius, style: .continuous).fill(theme.surface.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: panelRadius, style: .continuous)
                .strokeBorder(theme.lineStrong.color, lineWidth: theme.increaseContrast ? 2 : 1)
        )
        .environment(\.colorScheme, theme.appearance == .dark ? .dark : .light)
        .onChange(of: focusTrigger, initial: true) {
            guard focusTrigger > 0 else { return }
            focus = firstRowID.map { .row($0) } ?? .refresh
        }
        .onChange(of: firstRowID) { previous, first in
            guard focusTrigger > 0,
                  let moved = Self.focusWhenRowsArrive(previous: previous, first: first, focus: focus) else { return }
            focus = moved
        }
    }

    /// Opened while loading or failed, focus asked for Refresh: a SwiftUI
    /// Button takes it only with keyboard navigation on, otherwise focus is
    /// nowhere. When the first rows arrive, either way, focus moves to the
    /// first row, so the first Tab shows the ring on a row (AC-G14). Focus
    /// already on a row stays put. Returns nil for no change.
    static func focusWhenRowsArrive(previous: String?, first: String?, focus: Focus?) -> Focus? {
        guard previous == nil, let first, focus == nil || focus == .refresh else { return nil }
        return .row(first)
    }

    private var firstRowID: String? {
        for status in tools {
            if let row = PanelText.rows(status, now: now).first { return rowID(status.tool, row.kind) }
        }
        return nil
    }

    private var header: some View {
        HStack(spacing: 8) {
            // The product name is neutral text: an ember or signal title read as
            // part of the "limit reached" alert (design-section §6, 2026-12-15).
            Text("Harness Gauge")
                .font(Typography.title)
                .foregroundStyle(theme.text.color)
                .captureRegion("title", theme.text)
            Spacer(minLength: 8)
            if let checked = PanelText.checked(
                lastAttempt: lastAttempt, isRefreshing: isRefreshing, checkFailed: checkFailed, now: now
            ) {
                Text(checked)
                    .font(Typography.secondary)
                    .foregroundStyle(theme.muted.color)
                    // "Couldn't check usage. Try Refresh." does not fit beside the
                    // title: it wraps to two lines, never truncates.
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
                    .captureRegion("checked", theme.muted)
                    .accessibilityLabel(
                        PanelText.checked(
                            lastAttempt: lastAttempt, isRefreshing: isRefreshing, checkFailed: checkFailed, now: now, spoken: true
                        ) ?? checked
                    )
            }
            RefreshButton(theme: theme, isActive: isRefreshing, isFocused: focus == .refresh, action: onRefresh)
                .focused($focus, equals: .refresh)
        }
        .padding(.bottom, 8)
    }

    private var divider: some View {
        Rectangle().fill(theme.line.color).frame(height: 1)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 4) {
            divider.padding(.bottom, 8)
            GlyphView(kind: .empty, color: theme.tint(.empty).color)
            Text(PanelText.emptyTitle)
                .font(Typography.primary)
                .foregroundStyle(theme.text.color)
                .captureRegion("empty title", theme.text)
            Text(PanelText.emptyBody)
                .font(Typography.secondary)
                .foregroundStyle(theme.muted.color)
                .captureRegion("empty body", theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(tools) { status in
                if let hint = PanelText.notFoundLine(status) {
                    Text(hint)
                        .font(Typography.secondary)
                        .foregroundStyle(theme.muted.color)
                        .captureRegion("\(status.tool.name) message", theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var legend: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
            ForEach([[GlyphKind.lasts, .runsOut], [.reached, .old]], id: \.self) { pair in
                GridRow {
                    ForEach(pair, id: \.self) { kind in
                        HStack(spacing: 4) {
                            GlyphView(kind: kind, color: theme.tint(kind).color, size: 12)
                            Text(Self.legendText(kind))
                                .captureRegion("legend \(Self.legendText(kind))", theme.muted)
                        }
                    }
                }
            }
        }
        .font(Typography.secondary)
        .foregroundStyle(theme.muted.color)
        .padding(.top, 8)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Glyph legend")
    }

    static func legendText(_ kind: GlyphKind) -> String {
        switch kind {
        case .lasts: "Lasts until reset"
        case .runsOut: "Runs out before reset"
        case .reached: "Limit reached"
        default: "Old data"
        }
    }
}

private struct ToolSection<FocusValue: Hashable>: View {
    let status: ToolStatus
    let now: Date
    let theme: Theme
    let animated: Bool
    var focus: FocusState<FocusValue?>.Binding
    let focusValue: (String) -> FocusValue

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    LogoView(tool: status.tool, color: theme.text.color)
                    Text(status.tool.name)
                        .font(Typography.primary)
                        .foregroundStyle(theme.text.color)
                        .captureRegion("\(status.tool.name) name", theme.text)
                }
                // The age of this tool's last good reading, never the last check (§4.7).
                if let age = PanelText.dataAge(status, now: now) {
                    HStack(alignment: .top, spacing: 6) {
                        if let glyph = PanelText.dataAgeGlyph(status) {
                            GlyphView(kind: glyph, color: theme.tint(glyph).color)
                        }
                        Text(age)
                            .font(Typography.secondary)
                            .foregroundStyle(theme.muted.color)
                            .captureRegion("\(status.tool.name) data age", theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                [status.tool.name, PanelText.dataAge(status, now: now, spoken: true)].compactMap { $0 }.joined(separator: ", ")
            )
            .accessibilityAddTraits(.isHeader)
            content
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder private var content: some View {
        switch status.data {
        case .loading:
            HStack(spacing: 6) {
                LoadingGlyph(color: theme.tint(.loading).color, animated: animated)
                Text("Reading usage…")
                    .font(Typography.secondary)
                    .foregroundStyle(theme.muted.color)
                    .captureRegion("\(status.tool.name) loading", theme.muted)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Loading \(status.tool.name) usage")
            skeleton(width: 1)
            skeleton(width: 0.6)
        case .error(let cause, _):
            // "Couldn't read usage" and the last reading are in the line under
            // the name, the last attempt in the header: here only the cause.
            if let cause {
                Text(cause)
                    .font(Typography.secondary)
                    .foregroundStyle(theme.muted.color)
                    .captureRegion("\(status.tool.name) cause", theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 20)
            }
        case .noReadingYet:
            // The header says the whole check failed; the line under the name
            // says there is no reading yet. Nothing else to show.
            EmptyView()
        case .notFound:
            // "No usage found yet" is only for the shared empty state, when no
            // tool was found at all; here the tool's own hint, without its name.
            if let note = PanelText.sectionHint(status) {
                HStack(alignment: .top, spacing: 6) {
                    GlyphView(kind: .empty, color: theme.tint(.empty).color)
                    Text(note)
                        .font(Typography.secondary)
                        .foregroundStyle(theme.muted.color)
                        .captureRegion("\(status.tool.name) note", theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        case .current, .old:
            if status.weeklyOnly {
                Text(PanelText.weeklyOnlyLine(status.tool))
                    .font(Typography.secondary)
                    .foregroundStyle(theme.muted.color)
                    .captureRegion("\(status.tool.name) weekly-only line", theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(PanelText.rows(status, now: now)) { row in
                // The system effect is disabled outside `.focusable()`, which
                // reads it: inside LimitRow it did not reach, and the blue
                // system ring drew instead of the custom one (AC-G14).
                let id = focusValue(rowID(status.tool, row.kind))
                LimitRow(row: row, theme: theme, isFocused: focus.wrappedValue == id)
                    .focusable()
                    .focusEffectDisabled()
                    .focused(focus, equals: id)
            }
        }
    }

    private func skeleton(width: CGFloat) -> some View {
        GeometryReader { proxy in
            RoundedRectangle(cornerRadius: 4).fill(theme.line.color).frame(width: proxy.size.width * width)
        }
        .frame(height: 10)
        .padding(.leading, 20)
        .accessibilityHidden(true)
    }
}

/// Glyph, label, %, meter and reason line. One VoiceOver element: label = tool
/// and limit, value = state, % and time (AC-G15). Glyph and meter are not read
/// separately.
private struct LimitRow: View {
    let row: LimitRowModel
    let theme: Theme
    /// From the panel's focus state: `\.isFocused` read here stayed false.
    let isFocused: Bool

    var body: some View {
        let tint = theme.tint(row.glyph)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                GlyphView(kind: row.glyph, color: tint.color)
                Text(row.kind.title)
                    .font(Typography.primary)
                    .foregroundStyle(theme.text.color)
                    .captureRegion("\(row.accessibilityLabel): label", theme.text)
                Spacer(minLength: 8)
                Text(row.pctText)
                    .font(Typography.primary)
                    .monospacedDigit()
                    .foregroundStyle(theme.text.color)
                    .captureRegion("\(row.accessibilityLabel): %", theme.text)
            }
            Meter(fraction: row.fraction, color: tint, hatched: row.isOld, projection: row.projection, theme: theme)
                .captureMeter("\(row.accessibilityLabel): meter", tint, endMark: !row.isOld && (row.projection ?? 0) > 1)
                .padding(.leading, 20)
                .padding(.trailing, 6)
            // Pending and early reasons run to two lines; they wrap, never truncate.
            // Old rows have none: their age is on the tool's data-age line.
            if !row.reason.isEmpty {
                Text(row.reason)
                    .font(Typography.secondary)
                    .foregroundStyle(theme.muted.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .captureRegion("\(row.accessibilityLabel): reason", theme.muted)
                    .padding(.leading, 20)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
        .focusRing(theme.focus, cornerRadius: 6, isFocused: isFocused)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
        .accessibilityValue(row.accessibilityValue)
    }
}

/// Where the meter draws its parts on a track of a given width (AC-G21): the
/// fill, the dashed projection from the fill to the projected % capped at the
/// track end, and the end mark when the projection passes 100%. Fill and
/// projection never pass the track; the end mark sits inside its last points,
/// standing `markOverhang` above and below it like the prototype's mark.
struct MeterGeometry: Equatable {
    static let height: CGFloat = 8
    static let markWidth: CGFloat = 3
    static let markOverhang: CGFloat = 3

    let width: CGFloat
    let fill: CGFloat
    /// The dashed projected segment; nil when the projection does not pass the fill.
    let projection: ClosedRange<CGFloat>?
    /// The end mark, in track coordinates; nil unless the projection passes 100%.
    let endMark: CGRect?

    init(fraction: Double, projection: Double? = nil, width: CGFloat) {
        func clamped(_ value: Double) -> CGFloat { CGFloat(min(1, max(0, value.isFinite ? value : 0))) * width }
        self.width = width
        fill = clamped(fraction)
        if let projection, projection.isFinite, clamped(projection) > fill {
            self.projection = fill...clamped(projection)
        } else {
            self.projection = nil
        }
        if let projection, projection.isFinite, projection > 1 {
            endMark = CGRect(
                x: width - Self.markWidth, y: -Self.markOverhang,
                width: Self.markWidth, height: Self.height + 2 * Self.markOverhang
            )
        } else {
            endMark = nil
        }
    }
}

/// An 8 pt track with a fill in the state colour, a dashed projected segment
/// up to the projected % (capped at the track end) and, when the projection
/// passes 100%, a vertical end mark in the same colour. Old readings draw a
/// neutral hatched fill and no projection. Hidden from VoiceOver: the row value
/// carries the numbers.
struct Meter: View {
    let fraction: Double
    let color: RGB
    var hatched = false
    /// Projected fraction at reset, uncapped (from the pace forecast).
    var projection: Double? = nil
    let theme: Theme

    var body: some View {
        GeometryReader { proxy in
            let geometry = MeterGeometry(fraction: fraction, projection: hatched ? nil : projection, width: proxy.size.width)
            ZStack(alignment: .leading) {
                Capsule().fill(theme.line.color)
                if hatched {
                    Hatch(color: color.color)
                        .frame(width: geometry.fill)
                        .clipShape(Capsule())
                } else {
                    Capsule().fill(color.color).frame(width: geometry.fill)
                }
                if let segment = geometry.projection {
                    UnevenRoundedRectangle(bottomTrailingRadius: 4, topTrailingRadius: 4)
                        .strokeBorder(color.color, style: StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
                        .frame(width: segment.upperBound - segment.lowerBound)
                        .offset(x: segment.lowerBound)
                }
                Capsule().strokeBorder(theme.lineStrong.color, lineWidth: 1)
            }
            .overlay(alignment: .topLeading) {
                if let mark = geometry.endMark {
                    // A 1 pt ring in the surface colour on its left, top and bottom
                    // keeps the mark apart from the dashed segment it ends.
                    ZStack(alignment: .topLeading) {
                        Rectangle()
                            .fill(theme.surface.color)
                            .frame(width: mark.width + 1, height: mark.height + 2)
                            .offset(x: mark.minX - 1, y: mark.minY - 1)
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(color.color)
                            .frame(width: mark.width, height: mark.height)
                            .offset(x: mark.minX, y: mark.minY)
                    }
                }
            }
        }
        .frame(height: MeterGeometry.height)
        .accessibilityHidden(true)
    }
}

private struct Hatch: View {
    let color: Color

    var body: some View {
        Canvas { context, size in
            var path = Path()
            var x: CGFloat = -size.height
            while x < size.width {
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += 6
            }
            context.stroke(path, with: .color(color), lineWidth: 3)
        }
    }
}

/// The custom focus ring of the rows and the Refresh button: a 2 pt stroke in
/// the theme's focus colour, drawn only while the control has focus and the
/// ring is allowed (AC-G14: after a click, not until Tab or an arrow key).
private struct FocusRing: ViewModifier {
    let color: RGB
    let cornerRadius: CGFloat
    let outset: CGFloat
    let isFocused: Bool

    @Environment(\.showsFocusRing) private var showsFocusRing

    func body(content: Content) -> some View {
        content.overlay(
            RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(color.color, lineWidth: 2)
                .padding(-outset)
                .opacity(isFocused && showsFocusRing ? 1 : 0)
        )
    }
}

private extension View {
    func focusRing(_ color: RGB, cornerRadius: CGFloat, outset: CGFloat = 0, isFocused: Bool) -> some View {
        modifier(FocusRing(color: color, cornerRadius: cornerRadius, outset: outset, isFocused: isFocused))
    }
}

struct RefreshButton: View {
    let theme: Theme
    let isActive: Bool
    let isFocused: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.clockwise")
                .font(Typography.secondaryStrong)
                .symbolEffect(.rotate, options: .repeat(.continuous), isActive: isActive && !reduceMotion)
                .foregroundStyle(theme.text.color)
                .frame(width: 28, height: 28)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(theme.lineStrong.color, lineWidth: theme.increaseContrast ? 2 : 1)
                )
                .focusRing(theme.focus, cornerRadius: 8, outset: 3, isFocused: isFocused)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .help("Refresh now")
        .accessibilityLabel("Refresh now")
    }
}
