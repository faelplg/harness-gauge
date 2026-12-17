import Foundation
import Testing
@testable import HarnessGauge

/// AC-G13 and CDO rule 2: the drawn glyphs differ by shape, data states included,
/// so the state never depends on colour alone.
@MainActor
struct GlyphShapeTests {
    @Test func everyGlyphPairDiffersInShape() {
        let masks = GlyphCheck.renderedMasks()
        #expect(masks.count == GlyphKind.allCases.count)
        let result = GlyphCheck.evaluate(masks)
        #expect(result.visibleMin >= GlyphCheck.minVisiblePixels)
        #expect(result.distanceMin >= GlyphCheck.minShapeDistance, "smallest 1 - IoU \(result.distanceMin)")
        #expect(result.pass)
    }

    @Test func aStateDrawnWithAnotherStatesGlyphFails() {
        let masks = GlyphCheck.renderedMasks([.lasts, .runsOut, .lasts])
        #expect(!GlyphCheck.evaluate(masks).pass)
    }
}
