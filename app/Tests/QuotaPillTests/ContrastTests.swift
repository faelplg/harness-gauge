import Foundation
import Testing
@testable import QuotaPill

/// AC-G11, AC-G12, AC-G22: contrast computed from the Theme constants the app draws.
struct ContrastTests {
    @Test func wcagRatioMatchesKnownValues() {
        #expect(abs(RGB.white.contrast(with: .black) - 21) < 0.001)
        #expect(abs(RGB(hex: 0x777777).contrast(with: .white) - 4.48) < 0.01)
        #expect(RGB.white.contrast(with: .white) == 1)
    }

    @Test func theDesignSystemsTokensAreTheApprovedValues() {
        #expect(Tokens.paperWarn.hex == "#8A5A00")
        #expect(Tokens.paperAccentFg == Tokens.emberDeep)
        #expect(Tokens.stateNeutral.hex == "#B4AF9F")
        #expect(Tokens.paperStateNeutral.hex == "#4F535C")
        #expect(Theme(appearance: .dark, increaseContrast: false).surface.hex == "#0C1630")
        #expect(Theme(appearance: .light, increaseContrast: false).surface.hex == "#EFE5CF")
    }

    @Test func panelTextMeetsFourAndAHalfInEveryTheme() {
        for theme in Theme.all {
            for (name, color) in theme.textColors {
                #expect(color.contrast(with: theme.surface) >= 4.5, "\(name) in \(theme.name)")
            }
        }
    }

    @Test func panelGlyphsMetersTrackEdgeAndFocusMeetThree() {
        for theme in Theme.all {
            for (name, color) in theme.nonTextColors {
                #expect(color.contrast(with: theme.surface) >= 3, "\(name) in \(theme.name)")
            }
            // Inner marks are knocked out to the surface: mark vs fill = fill vs surface.
            for kind in [GlyphKind.lasts, .runsOut, .reached] {
                #expect(theme.tint(kind).contrast(with: theme.surface) >= 3, "\(kind) inner mark in \(theme.name)")
            }
        }
    }

    @Test func increaseContrastStrengthensSecondaryTextAndEdges() {
        for appearance in Appearance.allCases {
            let normal = Theme(appearance: appearance, increaseContrast: false)
            let strong = Theme(appearance: appearance, increaseContrast: true)
            #expect(strong.muted.contrast(with: strong.surface) > normal.muted.contrast(with: normal.surface))
            #expect(strong.lineStrong.contrast(with: strong.surface) > normal.lineStrong.contrast(with: normal.surface))
            #expect(strong.line.contrast(with: strong.surface) > normal.line.contrast(with: normal.surface))
        }
    }

    @Test func barGlyphsAndLogosMeetThreeOnEveryBarBackground() {
        #expect(Theme(appearance: .light, increaseContrast: false).barBackgrounds.map(\.hex) == ["#FFFFFF", "#ECECEC", "#D6D6D6"])
        #expect(Theme(appearance: .dark, increaseContrast: false).barBackgrounds.map(\.hex) == ["#000000", "#1F1F22", "#3A3A3A"])
        for theme in Theme.all {
            for background in theme.barBackgrounds {
                for kind in GlyphKind.allCases {
                    #expect(theme.tint(kind).contrast(with: background) >= 3, "\(kind) on \(background.hex), \(theme.name)")
                }
                // Logos and % share the bar foreground: 4.5 as text, which covers 3 as non-text.
                #expect(theme.barForeground.over(background).contrast(with: background) >= 4.5, "foreground on \(background.hex)")
            }
        }
    }

    /// CDO rule 1: the state colour paints the glyph only; the % is the bar foreground in every state.
    @Test func theBarPercentUsesTheBarForegroundInEveryState() {
        for theme in Theme.all {
            for kind in GlyphKind.allCases {
                let segment = BarSegment(tool: .claude, glyph: kind, text: "45%")
                #expect(BarView.textColor(for: segment, theme) == theme.barForeground)
                #expect(BarView.foreground(theme) == theme.barForeground)
            }
        }
    }

    /// The loading dots stay >= 3:1 at every point of their pulse, in every panel theme.
    @Test func theLoadingPulseNeverDropsBelowThree() {
        let samples = (0..<240).map { Date(timeIntervalSinceReferenceDate: 1_000 + Double($0) * 0.01) }
        let opacities = samples.flatMap(LoadingGlyph.opacities)
        let faintest = opacities.min() ?? 0
        #expect(faintest >= LoadingGlyph.minOpacity - 0.0001)
        #expect((opacities.max() ?? 0) <= 1)
        for theme in Theme.all {
            let dot = theme.tint(.loading).over(theme.surface, alpha: faintest)
            #expect(dot.contrast(with: theme.surface) >= 3, "faintest dot in \(theme.name): \(dot.contrast(with: theme.surface))")
        }
    }

    @Test func dataStatesUseTheNeutralColourAndNeverAQuotaColour() {
        for theme in Theme.all {
            let quota = [GlyphKind.lasts, .runsOut, .reached].map(theme.tint)
            #expect(Set(quota).count == 3)
            for kind in [GlyphKind.old, .error, .loading, .empty] {
                #expect(theme.tint(kind) == theme.neutral)
                #expect(!quota.contains(theme.tint(kind)))
            }
        }
    }

    @Test func statesNeverUseTheBrandAccent() {
        // --lw-signal never marks a state.
        for theme in Theme.all {
            #expect(!GlyphKind.allCases.map(theme.tint).contains(Tokens.signal))
        }
        #expect(Theme(appearance: .dark, increaseContrast: false).accent == Tokens.signal)
        // On paper the design table makes the name accent (--lw-paper-accent-fg) an alias of
        // --lw-ember-deep, which is also "limit reached" on paper. The name is text and the state
        // is a shape, so they never share a role; flagged for CDO at the visual gate.
        #expect(Theme(appearance: .light, increaseContrast: false).accent == Tokens.paperAccentFg)
    }
}

/// AC-G13: the glyph-shape check behind the capture command.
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

    /// CDO rule 2: two states with the same silhouette and inner mark fail.
    @Test func twoStatesSharingAShapeFail() {
        #expect(!GlyphCheck.evaluate([mask(0..<30), mask(40..<70), mask(0..<30)]).pass)
        #expect(!GlyphCheck.evaluate([mask(0..<30), mask(2..<30)]).pass)
    }

    @Test func oneGlyphAloneFails() {
        #expect(!GlyphCheck.evaluate([mask(0..<30)]).pass)
    }
}
