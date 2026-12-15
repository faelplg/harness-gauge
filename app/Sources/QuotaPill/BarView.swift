import AppKit
import SwiftUI

/// The menu bar item's content: per tool, logo + glyph + %. The state colour
/// paints the glyph only; the logo and the % use the bar foreground, like the
/// bar's own text (CDO rule: a state colour as text fails contrast on light
/// bars). The live item and the captures draw this same view.
struct BarView: View {
    let segments: [BarSegment]
    let theme: Theme

    /// Space between the two tool segments (AC-G2: at least 6 pt).
    static let segmentGap: CGFloat = 6
    /// Space between logo, glyph and % inside a segment.
    static let innerGap: CGFloat = 2
    static let height: CGFloat = 22

    var body: some View {
        HStack(spacing: Self.segmentGap) {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                HStack(spacing: Self.innerGap) {
                    if let tool = segment.tool {
                        LogoView(tool: tool, color: Self.foreground(theme).color)
                    }
                    GlyphView(kind: segment.glyph, color: Self.glyphColor(segment.glyph, theme).color)
                    if let text = segment.text {
                        Text(text)
                            .font(Typography.bar)
                            .monospacedDigit()
                            .foregroundStyle(Self.textColor(for: segment, theme).color)
                            .fixedSize()
                    }
                }
            }
        }
        .frame(height: Self.height)
        .fixedSize()
    }

    static func foreground(_ theme: Theme) -> Paint { theme.barForeground }

    static func glyphColor(_ kind: GlyphKind, _ theme: Theme) -> RGB { theme.tint(kind) }

    /// The % is always the bar foreground, in every state.
    static func textColor(for segment: BarSegment, _ theme: Theme) -> Paint { theme.barForeground }
}

@MainActor
enum BarRenderer {
    /// The bar content as a non-template image (the glyph keeps its colour),
    /// drawn for the given appearance and screen scale.
    static func image(_ segments: [BarSegment], theme: Theme, scale: CGFloat) -> NSImage? {
        let renderer = ImageRenderer(content: BarView(segments: segments, theme: theme))
        renderer.scale = scale
        guard let image = renderer.nsImage else { return nil }
        image.isTemplate = false
        return image
    }

    /// Width of the content in points, from the same layout the item draws.
    static func width(_ segments: [BarSegment], theme: Theme) -> CGFloat {
        let renderer = ImageRenderer(content: BarView(segments: segments, theme: theme))
        renderer.scale = 1
        return renderer.cgImage.map { CGFloat($0.width) } ?? 0
    }
}
