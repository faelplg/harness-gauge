import AppKit
import SwiftUI

/// The menu bar item's content: per tool, logo + glyph + %. The state colour
/// paints the glyph only; the logo and the % use the bar foreground, like the
/// bar's own text (CDO rule: a state colour as text fails contrast on light
/// bars). The live item and the captures draw this same view.
struct BarView: View {
    let segments: [BarSegment]
    let theme: Theme
    /// The item is pressed (its panel is open).
    var highlighted = false

    /// Space between the two tool segments (AC-G2: at least 6 pt).
    static let segmentGap: CGFloat = 6
    /// Space between logo, glyph and % inside a segment.
    static let innerGap: CGFloat = 2
    /// Height of renders that have no real menu bar (captures, tests): the bar
    /// measured on a 14" MacBook Pro with a notch, macOS 26 (22 pt).
    ///
    /// AC-G14 says the item is 24 pt tall ("the menu bar height, per HIG"),
    /// but the real bar is `NSStatusBar.system.thickness` (22 pt there), and a
    /// 24 pt image made the status item taller than the bar. The live item
    /// follows the real bar; see `StatusItemController.show`.
    static let fixtureHeight: CGFloat = 22

    /// The image height: the menu bar thickness. Logo and glyph stay centred.
    var height: CGFloat = BarView.fixtureHeight

    var body: some View {
        HStack(spacing: Self.segmentGap) {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                HStack(spacing: Self.innerGap) {
                    if let tool = segment.tool {
                        LogoView(tool: tool, color: Self.foreground(theme).color)
                    }
                    GlyphView(kind: segment.glyph, color: Self.glyphColor(segment.glyph, theme, highlighted: highlighted).color)
                    if let text = segment.text {
                        Text(text)
                            // Proportional digits: tabular ones make two "100%" segments
                            // 150 pt wide, past the ~145 pt budget (AC-G17).
                            .font(Typography.bar)
                            .foregroundStyle(Self.textColor(for: segment, theme).color)
                            .fixedSize()
                    }
                }
            }
        }
        .frame(height: height)
        .fixedSize()
    }

    nonisolated static func foreground(_ theme: Theme) -> Paint { theme.barForeground }

    /// The state colour, or the bar foreground while the item is highlighted
    /// (panel open): over the highlight some state colours fall under 3:1, and
    /// the shape already carries the state (CDO rule 2).
    nonisolated static func glyphColor(_ kind: GlyphKind, _ theme: Theme, highlighted: Bool = false) -> Paint {
        highlighted ? theme.barForeground : Paint(rgb: theme.tint(kind), alpha: 1)
    }

    /// The % is always the bar foreground, in every state.
    nonisolated static func textColor(for segment: BarSegment, _ theme: Theme) -> Paint { theme.barForeground }
}

@MainActor
enum BarRenderer {
    /// The bar content as a non-template image (the glyph keeps its colour),
    /// drawn for the given appearance and screen scale.
    static func image(
        _ segments: [BarSegment], theme: Theme, highlighted: Bool = false,
        height: CGFloat = BarView.fixtureHeight, scale: CGFloat
    ) -> NSImage? {
        let renderer = ImageRenderer(content: BarView(segments: segments, theme: theme, highlighted: highlighted, height: height))
        renderer.scale = scale
        guard let image = renderer.nsImage else { return nil }
        image.isTemplate = false
        return image
    }

    /// Width of the content in points, from the same layout the item draws, at
    /// a screen scale (2 on every notched MacBook, the AC-G17 target): text is
    /// pixel-snapped, so the width depends on the scale.
    static func width(_ segments: [BarSegment], theme: Theme, scale: CGFloat = 2) -> CGFloat {
        let renderer = ImageRenderer(content: BarView(segments: segments, theme: theme))
        renderer.scale = scale
        return renderer.cgImage.map { CGFloat($0.width) / scale } ?? 0
    }
}
