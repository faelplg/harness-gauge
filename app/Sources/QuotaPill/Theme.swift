import AppKit
import SwiftUI

/// An opaque sRGB colour, kept as numbers so contrast can be computed from
/// exactly what the app draws.
struct RGB: Equatable, Hashable, Sendable {
    let red: Double
    let green: Double
    let blue: Double

    init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }

    static let white = RGB(hex: 0xFFFFFF)
    static let black = RGB(hex: 0x000000)

    /// This colour painted at `alpha` over `background` (source-over in sRGB, as SwiftUI blends).
    func over(_ background: RGB, alpha: Double) -> RGB {
        RGB(
            red: red * alpha + background.red * (1 - alpha),
            green: green * alpha + background.green * (1 - alpha),
            blue: blue * alpha + background.blue * (1 - alpha)
        )
    }

    /// WCAG 2.x relative luminance.
    var luminance: Double {
        func linear(_ c: Double) -> Double {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG 2.x contrast ratio, from 1 to 21.
    func contrast(with other: RGB) -> Double {
        let (a, b) = (luminance, other.luminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    var hex: String {
        String(format: "#%02X%02X%02X",
               Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded()))
    }

    var color: Color {
        Color(nsColor: NSColor(srgbRed: red, green: green, blue: blue, alpha: 1))
    }
}

/// A colour with alpha that is drawn over a background the app does not
/// control (the menu bar), so its contrast is computed per background.
struct Paint: Equatable, Sendable {
    let rgb: RGB
    let alpha: Double

    func over(_ background: RGB) -> RGB { rgb.over(background, alpha: alpha) }

    var color: Color { rgb.color.opacity(alpha) }
}

/// Longward tokens, from design-systems longward-design-system/brand/tokens.css.
/// Alpha tokens are flattened over the opaque surface they sit on, so every
/// colour here is exactly what the panel draws.
enum Tokens {
    static let night = RGB(hex: 0x0C1630)
    static let paper = RGB(hex: 0xEFE5CF)
    static let ink = RGB(hex: 0x141A26)
    static let cosmos = RGB(hex: 0x2C5E93)
    static let sky = RGB(hex: 0x7FA6C9)
    static let gold = RGB(hex: 0xE7B04A)
    static let danger = RGB(hex: 0xFF8A6B)
    static let emberDeep = RGB(hex: 0xA82D1C)
    static let signal = RGB(hex: 0xE5622B)

    // design-systems#116 (PR #117, head 82a32d2, pending merge): the four r2
    // tokens approved by CDO, kept as local values until that PR lands. Change
    // them here if the PR changes.
    /// --lw-paper-warn.
    static let paperWarn = RGB(hex: 0x8A5A00)
    /// --lw-paper-accent-fg: alias of --lw-ember-deep.
    static let paperAccentFg = emberDeep
    /// --lw-state-neutral: paper at 70% over night, flattened.
    static let stateNeutral = RGB(hex: 0xB4AF9F)
    /// --lw-paper-state-neutral: ink at 72% over paper, flattened.
    static let paperStateNeutral = RGB(hex: 0x4F535C)
}

/// Light or dark, as the menu bar item's effective appearance reports it.
enum Appearance: String, CaseIterable, Sendable {
    case light, dark

    init(_ appearance: NSAppearance) {
        let match = appearance.bestMatch(from: [.aqua, .darkAqua, .vibrantLight, .vibrantDark])
        self = match == .darkAqua || match == .vibrantDark ? .dark : .light
    }
}

/// What a glyph stands for. Quota glyphs use a state colour; data-state glyphs
/// use the neutral colour, never a quota colour.
enum GlyphKind: String, CaseIterable, Sendable {
    case lasts, runsOut, reached, old, error, loading, empty

    var isQuotaState: Bool { self == .lasts || self == .runsOut || self == .reached }
}

/// Every colour the menu bar item and the panel draw, for one appearance, with
/// or without Increase Contrast. Colours never come from the system, so the
/// contrast tests check exactly what is drawn.
struct Theme: Equatable, Sendable {
    let appearance: Appearance
    let increaseContrast: Bool

    static let all: [Theme] = Appearance.allCases.flatMap { appearance in
        [false, true].map { Theme(appearance: appearance, increaseContrast: $0) }
    }

    var name: String { appearance.rawValue + (increaseContrast ? " + Increase Contrast" : "") }

    private var dark: Bool { appearance == .dark }

    /// Opaque panel background: --lw-night or --lw-paper. No material.
    var surface: RGB { dark ? Tokens.night : Tokens.paper }
    /// Primary text: --lw-paper on night, --lw-paper-fg (--lw-ink) on paper.
    var text: RGB { dark ? Tokens.paper : Tokens.ink }
    /// Secondary text: --lw-fg-muted (paper .7) or --lw-paper-muted (ink .72); .92 with Increase Contrast.
    var muted: RGB {
        let alpha = increaseContrast ? 0.92 : (dark ? 0.7 : 0.72)
        return text.over(surface, alpha: alpha)
    }
    /// Dividers and the meter track: --lw-line (paper .14) or --lw-paper-line (ink .16); .3 with Increase Contrast.
    var line: RGB {
        let alpha = increaseContrast ? 0.3 : (dark ? 0.14 : 0.16)
        return text.over(surface, alpha: alpha)
    }
    /// Meter track edge and button boundary: --lw-line-control (paper .4) or
    /// --lw-paper-line-strong (ink .5); .8 / .85 with Increase Contrast.
    var lineStrong: RGB {
        let alpha = dark ? (increaseContrast ? 0.8 : 0.4) : (increaseContrast ? 0.85 : 0.5)
        return text.over(surface, alpha: alpha)
    }
    /// Focus ring: --lw-focus (gold) or --lw-paper-focus (ink).
    var focus: RGB { dark ? Tokens.gold : Tokens.ink }
    /// Product name only, never a state: --lw-signal or --lw-paper-accent-fg.
    var accent: RGB { dark ? Tokens.signal : Tokens.paperAccentFg }
    /// Neutral data states: --lw-state-neutral or --lw-paper-state-neutral.
    var neutral: RGB { dark ? Tokens.stateNeutral : Tokens.paperStateNeutral }

    /// Glyph and meter colour for a state, in the panel and in the bar.
    func tint(_ kind: GlyphKind) -> RGB {
        switch kind {
        case .lasts: dark ? Tokens.sky : Tokens.cosmos
        case .runsOut: dark ? Tokens.gold : Tokens.paperWarn
        case .reached: dark ? Tokens.danger : Tokens.emberDeep
        case .old, .error, .loading, .empty: neutral
        }
    }

    /// Menu bar text and logos, like the bar's own text colour: black .85 on a
    /// light bar, white .88 on a dark one; fully opaque with Increase Contrast.
    var barForeground: Paint {
        Paint(rgb: dark ? .white : .black, alpha: increaseContrast ? 1 : (dark ? 0.88 : 0.85))
    }

    /// Menu bar backgrounds the item is checked against (AC-G11). macOS draws
    /// the real bar; these are the extremes it can take.
    var barBackgrounds: [RGB] {
        dark ? [RGB(hex: 0x000000), RGB(hex: 0x1F1F22), RGB(hex: 0x3A3A3A)]
            : [RGB(hex: 0xFFFFFF), RGB(hex: 0xECECEC), RGB(hex: 0xD6D6D6)]
    }

    /// Every colour the panel uses for text.
    var textColors: [(name: String, rgb: RGB)] {
        [("text", text), ("muted", muted), ("accent", accent)]
    }

    /// Every non-text colour the panel draws that must reach 3:1 against the surface.
    var nonTextColors: [(name: String, rgb: RGB)] {
        GlyphKind.allCases.map { ("glyph \($0.rawValue)", tint($0)) } + [("track edge", lineStrong), ("focus", focus)]
    }
}

/// Type sizes (AC-G19). Every font in the app comes from here.
enum Typography {
    /// Primary text: title, tool names, row labels, %.
    static let primarySize: CGFloat = 13
    /// Secondary text: reason and reset lines, "Updated …", legend, data age.
    static let secondarySize: CGFloat = 11
    /// The product name in the panel header.
    static let titleSize: CGFloat = 14

    static let title = Font.system(size: titleSize, weight: .bold)
    static let primary = Font.system(size: primarySize, weight: .semibold)
    static let primaryRegular = Font.system(size: primarySize)
    static let secondary = Font.system(size: secondarySize)
    static let secondaryStrong = Font.system(size: secondarySize, weight: .semibold)
    /// The % in the menu bar.
    static let bar = Font.system(size: primarySize, weight: .medium)
}
