import Foundation
import SwiftUI
import Testing
@testable import QuotaPill

/// Checks on what the views actually draw and expose, not only on the model.
@MainActor
struct RenderTests {
    private let now = Fixture.now

    private func render(_ view: some View, scale: CGFloat = 2) throws -> Bitmap {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        return try Bitmap(try #require(renderer.cgImage))
    }

    /// CDO rule 1: the % is painted in the bar foreground, never the state colour.
    @Test func theBarPercentPixelsAreTheBarForeground() throws {
        let scale: CGFloat = 2
        for theme in Theme.all {
            let background = theme.barBackgrounds[1]
            for kind in [GlyphKind.lasts, .runsOut, .reached] {
                let segment = BarSegment(tool: .claude, glyph: kind, text: "85%")
                let bitmap = try render(BarView(segments: [segment], theme: theme).background(background.color), scale: scale)
                // Logo 16 + gap 2 + glyph 14 + gap 2: the text starts 34 pt in.
                let textStart = Int((16 + 2 + 14 + 2) * scale)
                let text = bitmap.crop(x: textStart, width: bitmap.width - textStart)
                let ink = text.pixels.filter { $0 != background }
                #expect(ink.count > 100, "no % pixels for \(kind) in \(theme.name)")
                let allNeutral = ink.allSatisfy { $0.isNeutral }
                #expect(allNeutral, "% drawn in a colour for \(kind) in \(theme.name)")
                let core = ink.map { $0.contrast(with: background) }.max() ?? 0
                #expect(core >= 4.5, "% core \(core) for \(kind) in \(theme.name)")
            }
        }
    }

    /// The glyph region, by contrast, carries the state colour.
    @Test func theBarGlyphPixelsCarryTheStateColour() throws {
        let theme = Theme(appearance: .light, increaseContrast: false)
        let background = theme.barBackgrounds[1]
        let bitmap = try render(BarView(segments: [BarSegment(tool: .claude, glyph: .runsOut, text: "85%")], theme: theme)
            .background(background.color))
        let glyph = bitmap.crop(x: Int(18 * 2), width: Int(14 * 2))
        #expect(glyph.pixels.contains { $0.hex == theme.tint(.runsOut).hex })
    }

    /// Pressed (panel open), over the simulated highlight, the glyph is the bar
    /// foreground and stays >= 3:1 on every bar background, in every theme.
    @Test func thePressedGlyphStaysAboveThreeOverTheHighlight() throws {
        for theme in Theme.all {
            for bar in theme.barBackgrounds {
                let behind = theme.barForeground.rgb.over(bar, alpha: 0.18)
                for kind in [GlyphKind.lasts, .runsOut, .reached, .old, .error] {
                    let segment = BarSegment(tool: .claude, glyph: kind, text: "85%")
                    let bitmap = try render(BarView(segments: [segment], theme: theme, highlighted: true).background(behind.color))
                    let glyph = bitmap.crop(x: 18 * 2, width: 14 * 2)
                    let ink = glyph.pixels.filter { $0.contrast(with: behind) > 1.05 }
                    #expect(ink.count > 20, "no glyph for \(kind) on \(bar.hex) in \(theme.name)")
                    let allNeutral = ink.allSatisfy { $0.isNeutral }
                    #expect(allNeutral, "pressed glyph in a colour for \(kind) in \(theme.name)")
                    let core = ink.map { $0.contrast(with: behind) }.max() ?? 0
                    #expect(core >= 3, "pressed \(kind) core \(core) on \(bar.hex) in \(theme.name)")
                }
            }
        }
    }

    /// AC-G17: two 3-digit % segments fit the ~145 pt budget of content width.
    /// With tabular digits (CDO follow-up on #37) they measure 149 pt, 4 pt over:
    /// a known issue until CDO decides, since the logo 16, glyph 14, % 13 and
    /// gap 6 sizes stay as approved. The hard cap still catches any growth.
    @Test func twoFullSegmentsFitTheWidthBudget() {
        let full = [BarSegment(tool: .claude, glyph: .reached, text: "100%"), BarSegment(tool: .codex, glyph: .reached, text: "100%")]
        let width = BarRenderer.width(full, theme: Theme(appearance: .light, increaseContrast: false))
        #expect(width <= 149, "two 100% segments: \(width) pt")
        withKnownIssue("Tabular digits put two 100% segments at 149 pt, over the ~145 pt budget; pending CDO") {
            #expect(width <= 145, "two 100% segments: \(width) pt")
        }
    }

    /// AC-G14: the image is as tall as the menu bar it is given (the live item
    /// passes NSStatusBar.system.thickness), with logo and glyph centred.
    @Test func theItemImageIsAsTallAsTheBarWithContentCentred() throws {
        let theme = Theme(appearance: .light, increaseContrast: false)
        let segments = [BarSegment(tool: .claude, glyph: .reached, text: "100%")]
        #expect(BarView.fixtureHeight == 22)
        for height in [CGFloat(22), 24] {
            let image = try #require(BarRenderer.image(segments, theme: theme, height: height, scale: 2))
            #expect(image.size.height == height)
            let background = theme.barBackgrounds[0]
            let bitmap = try render(BarView(segments: segments, theme: theme, height: height).background(background.color))
            #expect(bitmap.height == Int(height * 2))
            for (start, size) in [(0, 16), (18, 14)] {
                let box = bitmap.crop(x: start * 2, width: size * 2)
                let rows = (0..<box.height).filter { y in (0..<box.width).contains { box.rgb(at: ($0, y)) != background } }
                let top = Double(try #require(rows.first)), bottom = Double(box.height - 1 - (try #require(rows.last)))
                #expect(abs(top - bottom) <= 2, "box at \(start) pt not centred in \(height) pt: \(top) above, \(bottom) below")
            }
        }
    }
}
