import Foundation
import Testing
@testable import QuotaPill

/// AC13: pill text >= 4.5:1 and glyphs >= 3:1 against the backing over a white
/// wallpaper, a black wallpaper and with Reduce Transparency, computed from the
/// colour constants the pill draws.
struct ContrastTests {
    @Test func wcagRatioMatchesKnownValues() {
        #expect(abs(RGB.white.contrast(with: .black) - 21) < 0.001)
        #expect(abs(RGB(hex: 0x777777).contrast(with: .white) - 4.48) < 0.01)
        #expect(RGB.white.contrast(with: .white) == 1)
    }

    @Test func textSitsOnAnOpaqueBacking() {
        #expect(Palette.backingOpacity == 1)
        #expect(Palette.worstCaseBackings.allSatisfy { $0.rgb == Palette.backing })
    }

    @Test func theExpandedPanelTextIsChecked() {
        let checked = Palette.textColors.map(\.rgb)
        for color in [Palette.text, Palette.muted, Palette.dimmed, Palette.red] {
            #expect(checked.contains(color))
        }
    }

    @Test(arguments: Palette.worstCaseBackings.map(\.rgb))
    func textMeetsFourAndAHalf(backing: RGB) {
        for (name, color) in Palette.textColors {
            #expect(color.contrast(with: backing) >= 4.5, "\(name) on \(backing.hex)")
        }
        for state in GaugeState.allCases {
            #expect(state.textColor.contrast(with: backing) >= 4.5, "\(state) text on \(backing.hex)")
        }
    }

    @Test(arguments: Palette.worstCaseBackings.map(\.rgb))
    func glyphsMeetThree(backing: RGB) {
        for state in GaugeState.allCases {
            #expect(state.tint.contrast(with: backing) >= 3, "\(state) glyph on \(backing.hex)")
        }
    }

    @Test func statesNeverUseTheBrandAccent() {
        #expect(!GaugeState.allCases.map(\.tint).contains(Palette.brandAccent))
        #expect(!GaugeState.allCases.map(\.textColor).contains(Palette.brandAccent))
    }
}

/// AC12: the glyph-shape check behind the capture command.
struct GlyphCheckTests {
    private func mask(_ on: Range<Int>, size: Int = 100) -> [Bool] {
        (0..<size).map { on.contains($0) }
    }

    @Test func distinctVisibleGlyphsPass() {
        let result = GlyphCheck.evaluate([mask(0..<30), mask(40..<70), mask(70..<100)])
        #expect(result.pass)
        #expect(result.visibleMin == 30)
        #expect(result.distanceMin == 1)
    }

    @Test func aBlankGlyphFailsEvenWhenTheShapesDiffer() {
        let result = GlyphCheck.evaluate([mask(0..<30), mask(40..<70), mask(0..<0)])
        #expect(!result.pass)
        #expect(result.visibleMin == 0)
    }

    @Test func identicalGlyphsFail() {
        #expect(!GlyphCheck.evaluate([mask(0..<30), mask(0..<30)]).pass)
    }

    @Test func oneGlyphAloneFails() {
        #expect(!GlyphCheck.evaluate([mask(0..<30)]).pass)
    }
}
