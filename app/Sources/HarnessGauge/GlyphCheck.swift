import Foundation

/// AC12: the state glyphs must stay distinguishable without colour. Every
/// glyph mask must first show visible pixels, so a blank glyph fails rather
/// than counting as a distinct shape; then every pair must differ in shape.
enum GlyphCheck {
    /// Fewest glyph pixels for a glyph to count as visible.
    static let minVisiblePixels = 20
    /// Smallest Jaccard distance between two glyph masks to count as different shapes.
    static let minShapeDistance = 0.3

    struct Result: Equatable {
        let visibleMin: Int
        let distanceMin: Double
        let pass: Bool
    }

    static func evaluate(_ masks: [[Bool]]) -> Result {
        let visibleMin = masks.map { $0.filter { $0 }.count }.min() ?? 0
        guard masks.count >= 2, visibleMin >= minVisiblePixels else {
            return Result(visibleMin: visibleMin, distanceMin: 0, pass: false)
        }
        var distanceMin = 1.0
        for i in masks.indices {
            for j in masks.indices where j > i {
                distanceMin = min(distanceMin, jaccardDistance(masks[i], masks[j]))
            }
        }
        return Result(visibleMin: visibleMin, distanceMin: distanceMin, pass: distanceMin >= minShapeDistance)
    }

    static func jaccardDistance(_ a: [Bool], _ b: [Bool]) -> Double {
        let union = zip(a, b).filter { $0 || $1 }.count
        let both = zip(a, b).filter { $0 && $1 }.count
        return union == 0 ? 0 : 1 - Double(both) / Double(union)
    }
}

import SwiftUI

extension GlyphCheck {
    /// Each glyph drawn alone at 14 pt, as a mask of its opaque pixels. Knocked-out
    /// inner marks are clear, so the mask holds the silhouette and the mark.
    @MainActor static func renderedMasks(_ kinds: [GlyphKind] = GlyphKind.allCases, scale: CGFloat = 4) -> [[Bool]] {
        kinds.map { kind in
            let renderer = ImageRenderer(content: GlyphView(kind: kind, color: .black))
            renderer.scale = scale
            guard let image = renderer.cgImage else { return [] }
            let (width, height) = (image.width, image.height)
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            bytes.withUnsafeMutableBytes { buffer in
                CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            return stride(from: 3, to: bytes.count, by: 4).map { bytes[$0] > 127 }
        }
    }
}
