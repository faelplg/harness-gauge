import SwiftUI

/// The state glyphs. The shape carries the state; colour only reinforces it
/// (AC-G13). Paths are the design prototype's, in a 16-unit box. Inner marks
/// are knocked out, so they show whatever is behind: the panel surface, or the
/// real menu bar.
///
/// - lasts: filled circle + check
/// - runsOut: filled triangle + "!"
/// - reached: filled rounded square + "×"
/// - old: dashed ring + clock hands
/// - error: outlined diamond + "!"
/// - loading: three dots
/// - empty: gauge outline
struct GlyphView: View {
    let kind: GlyphKind
    let color: Color
    var size: CGFloat = 14
    /// Opacity of each loading dot, for the pulse; all 1 when static.
    var dotOpacity: [Double] = [1, 1, 1]

    var body: some View {
        Canvas { context, canvas in
            Glyph.draw(kind, in: &context, size: canvas.width, color: color, dotOpacity: dotOpacity)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

enum Glyph {
    static func draw(_ kind: GlyphKind, in context: inout GraphicsContext, size: CGFloat, color: Color, dotOpacity: [Double]) {
        context.scaleBy(x: size / 16, y: size / 16)
        let shading = GraphicsContext.Shading.color(color)
        let round = StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round)

        func knockOut(_ draw: (inout GraphicsContext) -> Void) {
            var knock = context
            knock.blendMode = .destinationOut
            draw(&knock)
        }

        switch kind {
        case .lasts:
            context.fill(Path(ellipseIn: CGRect(x: 1, y: 1, width: 14, height: 14)), with: shading)
            knockOut { knock in
                var check = Path()
                check.move(to: CGPoint(x: 4.6, y: 8.3))
                check.addLine(to: CGPoint(x: 6.9, y: 10.6))
                check.addLine(to: CGPoint(x: 11.5, y: 5.7))
                knock.stroke(check, with: .color(.black), style: round)
            }
        case .runsOut:
            var triangle = Path()
            triangle.move(to: CGPoint(x: 8, y: 1))
            triangle.addLine(to: CGPoint(x: 15.4, y: 14.5))
            triangle.addLine(to: CGPoint(x: 0.6, y: 14.5))
            triangle.closeSubpath()
            context.fill(triangle, with: shading)
            context.stroke(triangle, with: shading, style: StrokeStyle(lineWidth: 0.8, lineJoin: .round))
            knockOut { knock in
                knock.fill(Path(roundedRect: CGRect(x: 7.05, y: 5.3, width: 1.9, height: 5), cornerRadius: 0.95), with: .color(.black))
                knock.fill(Path(ellipseIn: CGRect(x: 8 - 1.05, y: 12.4 - 1.05, width: 2.1, height: 2.1)), with: .color(.black))
            }
        case .reached:
            context.fill(Path(roundedRect: CGRect(x: 1, y: 1, width: 14, height: 14), cornerRadius: 2.2), with: shading)
            knockOut { knock in
                var cross = Path()
                cross.move(to: CGPoint(x: 5.4, y: 5.4))
                cross.addLine(to: CGPoint(x: 10.6, y: 10.6))
                cross.move(to: CGPoint(x: 10.6, y: 5.4))
                cross.addLine(to: CGPoint(x: 5.4, y: 10.6))
                knock.stroke(cross, with: .color(.black), style: round)
            }
        case .old:
            let ring = Path(ellipseIn: CGRect(x: 8 - 6.3, y: 8 - 6.3, width: 12.6, height: 12.6))
            context.stroke(ring, with: shading, style: StrokeStyle(lineWidth: 1.6, dash: [3, 1.8]))
            var hands = Path()
            hands.move(to: CGPoint(x: 8, y: 4.6))
            hands.addLine(to: CGPoint(x: 8, y: 8))
            hands.addLine(to: CGPoint(x: 10.4, y: 9.6))
            context.stroke(hands, with: shading, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        case .error:
            var diamond = Path()
            diamond.move(to: CGPoint(x: 8, y: 0.9))
            diamond.addLine(to: CGPoint(x: 15.1, y: 8))
            diamond.addLine(to: CGPoint(x: 8, y: 15.1))
            diamond.addLine(to: CGPoint(x: 0.9, y: 8))
            diamond.closeSubpath()
            context.stroke(diamond, with: shading, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            context.fill(Path(roundedRect: CGRect(x: 7.2, y: 4.3, width: 1.6, height: 4.9), cornerRadius: 0.8), with: shading)
            context.fill(Path(ellipseIn: CGRect(x: 8 - 0.95, y: 11.3 - 0.95, width: 1.9, height: 1.9)), with: shading)
        case .loading:
            for (index, x) in [3.0, 8, 13].enumerated() {
                var dot = context
                dot.opacity = index < dotOpacity.count ? dotOpacity[index] : 1
                dot.fill(Path(ellipseIn: CGRect(x: x - 1.6, y: 8 - 1.6, width: 3.2, height: 3.2)), with: shading)
            }
        case .empty:
            var gauge = Path()
            gauge.addArc(center: CGPoint(x: 8, y: 11.5), radius: 6, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
            let style = StrokeStyle(lineWidth: 1.7, lineCap: .round)
            context.stroke(gauge, with: shading, style: style)
            var needle = Path()
            needle.move(to: CGPoint(x: 8, y: 11.5))
            needle.addLine(to: CGPoint(x: 10.6, y: 6.8))
            context.stroke(needle, with: shading, style: style)
        }
    }
}

/// The loading glyph. It pulses in the panel unless Reduce Motion is on; the
/// menu bar always draws it static.
struct LoadingGlyph: View {
    let color: Color
    var animated = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if animated && !reduceMotion {
            TimelineView(.animation(minimumInterval: 1 / 15)) { context in
                GlyphView(kind: .loading, color: color, dotOpacity: Self.opacities(at: context.date))
            }
        } else {
            GlyphView(kind: .loading, color: color)
        }
    }

    /// The faintest a dot gets. The neutral colour at this opacity over either
    /// panel surface stays >= 3:1 (it needs .67 on paper, .51 on night).
    nonisolated static let minOpacity = 0.75

    /// Each dot pulses between `minOpacity` and 1 over 1.2 s, 0.2 s after the previous one.
    nonisolated static func opacities(at date: Date) -> [Double] {
        let t = date.timeIntervalSinceReferenceDate
        return (0..<3).map { index in
            var phase = ((t - Double(index) * 0.2) / 1.2).truncatingRemainder(dividingBy: 1)
            if phase < 0 { phase += 1 }
            return minOpacity + (1 - minOpacity) * (0.5 - 0.5 * cos(2 * .pi * phase))
        }
    }
}
