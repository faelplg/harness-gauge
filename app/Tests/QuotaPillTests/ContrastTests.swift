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

    @Test func backingCompositesAreTheWorstCases() {
        #expect(Palette.worstCaseBackings.map(\.rgb.hex) == ["#242D45", "#0B142B", "#0C1630"])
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
        let signal = RGB(hex: 0xE5622B)
        #expect(!GaugeState.allCases.map(\.tint).contains(signal))
    }
}
