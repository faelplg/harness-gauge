import AppKit
import SwiftUI

let panelWidth: CGFloat = 352
let panelRadius: CGFloat = 12

/// Focus identity of a limit row.
private func rowID(_ tool: Tool, _ kind: LimitKind) -> String { "\(tool.rawValue)-\(kind.rawValue)" }

/// What the live panel needs besides the store: the theme of the menu bar item
/// and a counter that moves focus into the panel each time it opens.
@MainActor @Observable
final class PanelModel {
    var theme = Theme(appearance: .light, increaseContrast: false)
    var openCount = 0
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
                    failure: store.failure, lastAttempt: store.lastAttempt
                ),
                updated: PanelText.updated(lastUpdated: store.lastUpdated, isLoading: store.isLoading, now: context.date),
                now: context.date,
                theme: model.theme,
                isRefreshing: store.isLoading,
                focusTrigger: model.openCount,
                onRefresh: { store.refresh(force: true) }
            )
        }
        .fixedSize()
        .onGeometryChange(for: CGSize.self, of: \.size) { onSize($0) }
    }
}

/// The panel for given readings. Opaque `--lw-night` or `--lw-paper`; no
/// material, translucency or vibrancy (AC-G20). Shared by the live panel and
/// the captures.
struct PanelContent: View {
    let tools: [ToolStatus]
    let updated: String?
    let now: Date
    let theme: Theme
    var isRefreshing = false
    var focusTrigger = 0
    var animated = true
    var onRefresh: () -> Void = {}

    private enum Focus: Hashable { case refresh, row(String) }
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
    }

    private var firstRowID: String? {
        for status in tools {
            if let row = PanelText.rows(status, now: now).first { return rowID(status.tool, row.kind) }
        }
        return nil
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Harness Gauge")
                .font(Typography.title)
                .foregroundStyle(theme.accent.color)
                .captureRegion("title", theme.accent)
            Spacer(minLength: 8)
            if let updated {
                Text(updated)
                    .font(Typography.secondary)
                    .foregroundStyle(theme.muted.color)
                    .captureRegion("updated", theme.muted)
            }
            RefreshButton(theme: theme, isActive: isRefreshing, action: onRefresh)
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
                if case .notFound(let message?) = status.data {
                    Text("\(status.tool.name): \(message)")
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
            HStack(spacing: 6) {
                LogoView(tool: status.tool, color: theme.text.color)
                Text(status.tool.name)
                    .font(Typography.primary)
                    .foregroundStyle(theme.text.color)
                    .captureRegion("\(status.tool.name) name", theme.text)
                if case .old(_, let lastReading) = status.data {
                    Text(lastReading.map { "last reading \(Format.ago($0, now: now))" } ?? "age unknown")
                        .font(Typography.secondary)
                        .foregroundStyle(theme.muted.color)
                        .captureRegion("\(status.tool.name) age", theme.muted)
                }
            }
            .accessibilityElement(children: .combine)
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
        case .error(let cause, let lastAttempt):
            message(glyph: .error, title: "Couldn't read usage", lines: [cause] + (lastAttempt.map { ["Last attempt \(Format.ago($0, now: now))"] } ?? []))
        case .notFound(let hint):
            message(glyph: .empty, title: PanelText.emptyTitle, lines: [hint ?? "Use \(status.tool.name) once and it shows up here."])
        case .current, .old:
            if status.weeklyOnly {
                Text(PanelText.weeklyOnlyLine(status.tool))
                    .font(Typography.secondary)
                    .foregroundStyle(theme.muted.color)
                    .captureRegion("\(status.tool.name) weekly-only line", theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if case .old(_, let lastReading) = status.data {
                HStack(alignment: .top, spacing: 6) {
                    GlyphView(kind: .old, color: theme.tint(.old).color)
                    Text(PanelText.oldNotice(lastReading: lastReading, now: now))
                        .font(Typography.secondary)
                        .foregroundStyle(theme.muted.color)
                        .captureRegion("\(status.tool.name) old notice", theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(PanelText.rows(status, now: now)) { row in
                LimitRow(row: row, theme: theme)
                    .focusable()
                    .focused(focus, equals: focusValue(rowID(status.tool, row.kind)))
            }
        }
    }

    private func message(glyph: GlyphKind, title: String, lines: [String]) -> some View {
        HStack(alignment: .top, spacing: 6) {
            GlyphView(kind: glyph, color: theme.tint(glyph).color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Typography.primary)
                    .foregroundStyle(theme.text.color)
                    .captureRegion("\(status.tool.name) message title", theme.text)
                ForEach(lines, id: \.self) { line in
                    Text(line)
                        .font(Typography.secondary)
                        .foregroundStyle(theme.muted.color)
                        .captureRegion("\(status.tool.name) message: \(line)", theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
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

    @Environment(\.isFocused) private var isFocused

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
            Meter(fraction: row.fraction, color: tint, hatched: row.isOld, theme: theme)
                .padding(.leading, 20)
                .padding(.trailing, 6)
            Text(row.reason)
                .font(Typography.secondary)
                .foregroundStyle(theme.muted.color)
                .captureRegion("\(row.accessibilityLabel): reason", theme.muted)
                .padding(.leading, 20)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(theme.focus.color, lineWidth: 2)
                .opacity(isFocused ? 1 : 0)
        )
        .focusEffectDisabled()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
        .accessibilityValue(row.accessibilityValue)
    }
}

/// Where the meter's fill ends on a track of a given width. Nothing is ever
/// placed outside the track.
struct MeterGeometry: Equatable {
    let fill: CGFloat

    init(fraction: Double, width: CGFloat) {
        fill = CGFloat(min(1, max(0, fraction.isFinite ? fraction : 0))) * width
    }
}

/// An 8 pt track with a fill in the state colour. Old readings draw a neutral
/// hatched fill. Hidden from VoiceOver: the row value carries the numbers.
struct Meter: View {
    let fraction: Double
    let color: RGB
    var hatched = false
    /// Projected fraction at reset, for the pace forecast of slice 3b. Slice 3a
    /// never passes one and draws no projected segment.
    var projection: Double? = nil
    let theme: Theme

    var body: some View {
        GeometryReader { proxy in
            let geometry = MeterGeometry(fraction: fraction, width: proxy.size.width)
            ZStack(alignment: .leading) {
                Capsule().fill(theme.line.color)
                if hatched {
                    Hatch(color: color.color)
                        .frame(width: geometry.fill)
                        .clipShape(Capsule())
                } else {
                    Capsule().fill(color.color).frame(width: geometry.fill)
                }
                Capsule().strokeBorder(theme.lineStrong.color, lineWidth: 1)
            }
        }
        .frame(height: 8)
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

private struct RefreshButton: View {
    let theme: Theme
    let isActive: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isFocused) private var isFocused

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
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(theme.focus.color, lineWidth: 2)
                        .padding(-3)
                        .opacity(isFocused ? 1 : 0)
                )
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .help("Refresh now")
        .accessibilityLabel("Refresh now")
    }
}
