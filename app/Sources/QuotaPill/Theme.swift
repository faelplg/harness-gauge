import AppKit
import SwiftUI

/// An opaque sRGB colour, kept as numbers so contrast can be computed from
/// exactly what the pill draws.
struct RGB: Equatable, Sendable {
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

/// Longward tokens (design-systems longward-design-system/brand/tokens.css,
/// with the design-systems#111 contrast fixes). The pill draws all text on an
/// opaque night backing inside the Liquid Glass rim, so these values hold over
/// any wallpaper.
/// The brand accent (--lw-signal) is reserved for the product name and never
/// marks a state.
enum Palette {
    /// --lw-night.
    static let backing = RGB(hex: 0x0C1630)
    /// Opacity of the backing under all text: opaque, so the wallpaper never shows through.
    static let backingOpacity = 1.0
    /// --lw-paper.
    static let text = RGB(hex: 0xEFE5CF)
    /// --lw-fg-muted: paper at 70% over night, flattened.
    static let muted = text.over(backing, alpha: 0.7)
    /// Dimmed stale/unknown state: paper at 62% over night, flattened.
    static let dimmed = text.over(backing, alpha: 0.62)
    /// OK: --lw-sky, the steel blue of the palette.
    static let steel = RGB(hex: 0x7FA6C9)
    /// Warn: --lw-gold.
    static let amber = RGB(hex: 0xE7B04A)
    /// Critical, and error text in the expanded panel: --lw-danger, the red tuned for dark surfaces.
    static let red = RGB(hex: 0xFF8A6B)
    /// --lw-signal, reserved for the product name; never a state.
    static let brandAccent = RGB(hex: 0xE5622B)

    /// Every colour the pill and its expanded panel use for text.
    static let textColors: [(name: String, rgb: RGB)] = [
        ("text", text), ("muted", muted), ("dimmed", dimmed), ("error", red),
    ]

    /// The backing as seen in the three AC13 conditions. Liquid Glass under the
    /// backing can only land between the white and black extremes.
    static let worstCaseBackings: [(name: String, rgb: RGB)] = [
        ("white wallpaper", backing.over(.white, alpha: backingOpacity)),
        ("black wallpaper", backing.over(.black, alpha: backingOpacity)),
        ("reduce transparency", backing),
    ]
}
