import CoreGraphics
import Foundation

extension RGB {
    /// Pure grey within 3/255 per channel.
    var isNeutral: Bool { spread <= 3 }

    var spread: Int {
        let channels = [red, green, blue].map { Int(($0 * 255).rounded()) }
        return (channels.max() ?? 0) - (channels.min() ?? 0)
    }
}

/// An opaque sRGB RGBA8 copy of an image, with (0, 0) at the top left.
struct Bitmap {
    let width: Int
    let height: Int
    private(set) var bytes: [UInt8]

    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let info = CGImageAlphaInfo.premultipliedLast.rawValue

    init(_ image: CGImage) throws {
        width = image.width
        height = image.height
        bytes = [UInt8](repeating: 0, count: width * height * 4)
        let (w, h) = (width, height)
        // The buffer must outlive both the context and the draw, so both happen inside this closure.
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: Self.space, bitmapInfo: Self.info
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { throw CollectorError.failed("Could not read the capture pixels.") }
    }

    private init(width: Int, height: Int, bytes: [UInt8]) {
        self.width = width
        self.height = height
        self.bytes = bytes
    }

    func rgb(at point: (x: Int, y: Int)) -> RGB {
        let i = (point.y * width + point.x) * 4
        return RGB(red: Double(bytes[i]) / 255, green: Double(bytes[i + 1]) / 255, blue: Double(bytes[i + 2]) / 255)
    }

    var pixels: [RGB] {
        (0..<height).flatMap { y in (0..<width).map { x in rgb(at: (x, y)) } }
    }

    /// The strongest contrast between `background` and any pixel that passes `include`
    /// and visibly differs from it; nil when there is none.
    func strongestContrast(against background: RGB, where include: (RGB) -> Bool) -> Double? {
        pixels.filter { $0 != background && include($0) }.map { $0.contrast(with: background) }.max()
    }

    /// The strongest contrast of any pixel that differs from `background`, or nil
    /// when fewer than `minimumPixels` differ (the region is empty).
    func strongestContrast(against background: RGB, minimumPixels: Int) -> Double? {
        let ink = pixels.filter { $0.contrast(with: background) > 1.05 }
        guard ink.count >= minimumPixels else { return nil }
        return ink.map { $0.contrast(with: background) }.max()
    }

    /// Pixels within `tolerance`/255 per channel of `color`.
    func pixels(near color: RGB, tolerance: Int) -> [RGB] {
        let target = [color.red, color.green, color.blue].map { Int(($0 * 255).rounded()) }
        return pixels.filter { pixel in
            let channels = [pixel.red, pixel.green, pixel.blue].map { Int(($0 * 255).rounded()) }
            return zip(channels, target).allSatisfy { abs($0 - $1) <= tolerance }
        }
    }

    /// The largest channel spread among pixels that differ from `background`.
    func maxSpread(differingFrom background: RGB) -> Int {
        pixels.filter { $0 != background }.map(\.spread).max() ?? 0
    }

    /// Pixels that stand out from `background`.
    func mask(differingFrom background: RGB) -> [Bool] {
        pixels.map { abs($0.luminance - background.luminance) > 0.02 || $0.contrast(with: background) > 1.15 }
    }

    /// The pixels inside `rect` (in pixels), clipped to the image.
    func crop(_ rect: CGRect) -> Bitmap {
        let x0 = max(0, Int(rect.minX.rounded(.down))), x1 = min(width, Int(rect.maxX.rounded(.up)))
        let y0 = max(0, Int(rect.minY.rounded(.down))), y1 = min(height, Int(rect.maxY.rounded(.up)))
        guard x1 > x0, y1 > y0 else { return Bitmap(width: 0, height: 0, bytes: []) }
        var out: [UInt8] = []
        out.reserveCapacity((x1 - x0) * (y1 - y0) * 4)
        for row in y0..<y1 {
            out += bytes[(row * width + x0) * 4..<(row * width + x1) * 4]
        }
        return Bitmap(width: x1 - x0, height: y1 - y0, bytes: out)
    }

    func crop(x: Int, width cropWidth: Int) -> Bitmap {
        var out: [UInt8] = []
        out.reserveCapacity(cropWidth * height * 4)
        for row in 0..<height {
            let start = (row * width + x) * 4
            out += bytes[start..<start + cropWidth * 4]
        }
        return Bitmap(width: cropWidth, height: height, bytes: out)
    }

    /// Applies `transform` to every pixel; captures are opaque, so alpha stays 255.
    func map(_ transform: (RGB) -> RGB) -> Bitmap {
        var out = bytes
        var cache: [UInt32: (UInt8, UInt8, UInt8)] = [:]
        for i in stride(from: 0, to: out.count, by: 4) {
            let key = UInt32(out[i]) << 16 | UInt32(out[i + 1]) << 8 | UInt32(out[i + 2])
            let mapped = cache[key] ?? {
                let c = transform(RGB(red: Double(out[i]) / 255, green: Double(out[i + 1]) / 255, blue: Double(out[i + 2]) / 255))
                let v = (UInt8((c.red * 255).rounded()), UInt8((c.green * 255).rounded()), UInt8((c.blue * 255).rounded()))
                cache[key] = v
                return v
            }()
            (out[i], out[i + 1], out[i + 2]) = mapped
        }
        return Bitmap(width: width, height: height, bytes: out)
    }

    func image() throws -> CGImage {
        var copy = bytes
        let (w, h) = (width, height)
        let image = copy.withUnsafeMutableBytes { buffer -> CGImage? in
            CGContext(
                data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: Self.space, bitmapInfo: Self.info
            )?.makeImage()
        }
        guard let image else { throw CollectorError.failed("Could not encode the simulated capture.") }
        return image
    }
}
