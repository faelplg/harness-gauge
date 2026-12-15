#if DEBUG
import AppKit
import SwiftUI

/// Debug builds only: renders the pill in each state from fixture readings,
/// without opening a window or touching the wallpaper or settings.
///
///     QuotaPill --render-captures <dir> --fixture <file>
///
/// `scripts/render-captures.ts` writes the fixture and runs this.
struct CaptureFixture: Decodable {
    struct Scenario: Decodable {
        let name: String
        let reports: [HarnessReport]
    }

    struct Notification: Decodable {
        let title: String
        let body: String
    }

    let now: Date
    let scenarios: [Scenario]
    let notification: Notification
}

@MainActor
enum Captures {
    private struct Wallpaper {
        let name: String
        let rgb: RGB
    }

    private static let wallpapers = [
        Wallpaper(name: "light", rgb: .white),
        Wallpaper(name: "dark", rgb: .black),
    ]

    private static let margin: CGFloat = 16
    private static let scale: CGFloat = 2

    static func run(_ arguments: [String]) -> Int32 {
        guard let dirIndex = arguments.firstIndex(of: "--render-captures"), dirIndex + 1 < arguments.count,
              let fixtureIndex = arguments.firstIndex(of: "--fixture"), fixtureIndex + 1 < arguments.count
        else {
            FileHandle.standardError.write(Data("Usage: QuotaPill --render-captures <dir> --fixture <file>\n".utf8))
            return 2
        }
        let dir = URL(fileURLWithPath: arguments[dirIndex + 1], isDirectory: true)
        do {
            let fixture = try Collector.decoder.decode(
                CaptureFixture.self, from: Data(contentsOf: URL(fileURLWithPath: arguments[fixtureIndex + 1]))
            )
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return try render(fixture, to: dir)
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            return 1
        }
    }

    private static func render(_ fixture: CaptureFixture, to dir: URL) throws -> Int32 {
        var allPass = true
        print("Contrast: foreground colours are the constants the pill and its expanded panel draw")
        print("(Palette.textColors and the state tints); the backing is sampled from the rendered pixels,")
        print("with the computed value next to it. Liquid Glass itself is not drawn by ImageRenderer;")
        print("the opaque backing sits over it, so Reduce Transparency shows the same backing.\n")
        print("| capture | backing (sampled) | backing (computed) | text min | glyph min | pass |")
        print("| --- | --- | --- | --- | --- | --- |")
        var lightCaptures: [(state: String, bitmap: Bitmap)] = []
        for scenario in fixture.scenarios {
            let rows = Gauge.rows(reports: scenario.reports, now: fixture.now)
            for wallpaper in wallpapers {
                let view = PillSummary(rows: rows)
                    .background(Backing())
                    .environment(\.colorScheme, .dark)
                    .padding(margin)
                    .background(wallpaper.rgb.color)
                let name = "pill-\(scenario.name)-\(wallpaper.name)"
                let bitmap = try Bitmap(try write(view, to: dir.appendingPathComponent("\(name).png")))
                if wallpaper.name == "light" { lightCaptures.append((scenario.name, bitmap)) }

                let sampled = bitmap.rgb(at: backingPoint(in: bitmap))
                let computed = Palette.backing.over(wallpaper.rgb, alpha: Palette.backingOpacity)
                let glyphs = [Gauge.summary(rows).tint] + rows.map(\.state.tint)
                let text = Palette.textColors.map { $0.rgb.contrast(with: sampled) }.min() ?? 0
                let glyph = glyphs.map { $0.contrast(with: sampled) }.min() ?? 0
                let pass = text >= 4.5 && glyph >= 3
                allPass = allPass && pass
                print("| \(name) | \(sampled.hex) | \(computed.hex) | \(fmt(text)):1 | \(fmt(glyph)):1 | \(pass ? "yes" : "NO") |")
            }
        }
        let rt = Palette.backing
        let rtText = Palette.textColors.map { $0.rgb.contrast(with: rt) }.min() ?? 0
        let rtGlyph = GaugeState.allCases.map { $0.tint.contrast(with: rt) }.min() ?? 0
        print("| reduce transparency (all states, computed) | - | \(rt.hex) | \(fmt(rtText)):1 | \(fmt(rtGlyph)):1 | \(rtText >= 4.5 && rtGlyph >= 3 ? "yes" : "NO") |")
        allPass = allPass && rtText >= 4.5 && rtGlyph >= 3

        allPass = try simulate(lightCaptures, to: dir) && allPass

        let note = NotificationPreview(title: fixture.notification.title, message: fixture.notification.body)
        try write(note, to: dir.appendingPathComponent("notification-rendered.png"))
        print("\nnotification-rendered.png: rendered notification content (title \"\(fixture.notification.title)\",")
        print("body \"\(fixture.notification.body)\"), not a screenshot of a real macOS notification.")
        return allPass ? 0 : 1
    }

    /// AC12: writes grayscale and colour-vision-deficiency versions of the
    /// light captures and checks that the four summary glyphs stay visible and
    /// distinct in each.
    private static func simulate(_ captures: [(state: String, bitmap: Bitmap)], to dir: URL) throws -> Bool {
        print("\nAC12 simulations of the light captures. Matrices: Machado, Oliveira and Fernandes (2009),")
        print("severity 1.0, applied to linear sRGB; grayscale is WCAG relative luminance.")
        print("glyph contrast: each state tint vs the backing after simulation (>= 3).")
        print("visible pixels: fewest glyph pixels in any state's summary-glyph mask (>= \(GlyphCheck.minVisiblePixels));")
        print("a blank glyph fails here before shapes are compared.")
        print("shape distance: smallest Jaccard distance between two states' masks (>= \(GlyphCheck.minShapeDistance)).\n")
        print("| simulation | glyph contrast min | visible pixels min | shape distance min | pass |")
        print("| --- | --- | --- | --- | --- |")
        var allPass = true
        for vision in Vision.allCases {
            var masks: [[Bool]] = []
            for (state, bitmap) in captures {
                let simulated = bitmap.map(vision.simulate)
                try write(simulated, to: dir.appendingPathComponent("sim-\(vision.name)-pill-\(state)-light.png"))
                masks.append(glyphMask(simulated))
            }
            let backing = vision.simulate(Palette.backing)
            let contrast = GaugeState.allCases.map { vision.simulate($0.tint).contrast(with: backing) }.min() ?? 0
            let shapes = GlyphCheck.evaluate(masks)
            let pass = contrast >= 3 && shapes.pass && masks.count == 4
            allPass = allPass && pass
            print("| \(vision.name) | \(fmt(contrast)):1 | \(shapes.visibleMin) | \(fmt(shapes.distanceMin)) | \(pass ? "yes" : "NO") |")
            if vision == .grayscale, let first = masks.first {
                // Self-check: the same masks with one glyph blanked out must fail.
                let blanked = [[Bool](repeating: false, count: first.count)] + masks.dropFirst()
                let rejected = !GlyphCheck.evaluate(blanked).pass
                allPass = allPass && rejected
                print("| self-check: grayscale with one glyph blank | - | \(GlyphCheck.evaluate(blanked).visibleMin) | - | \(rejected ? "fails as expected" : "NO, passed") |")
            }
        }
        return allPass
    }

    /// Between the backing's edge (margin + 2) and the summary glyph (margin + 12), at mid height.
    private static func backingPoint(in bitmap: Bitmap) -> (x: Int, y: Int) {
        (Int((margin + 6) * scale), bitmap.height / 2)
    }

    /// Pixels of the summary glyph area that stand out from the backing.
    private static func glyphMask(_ bitmap: Bitmap) -> [Bool] {
        let backing = bitmap.rgb(at: backingPoint(in: bitmap)).luminance
        let xs = Int((margin + 8) * scale)..<Int((margin + 30) * scale)
        let ys = (bitmap.height / 2 - Int(12 * scale))..<(bitmap.height / 2 + Int(12 * scale))
        return ys.flatMap { y in xs.map { x in abs(bitmap.rgb(at: (x, y)).luminance - backing) > 0.05 } }
    }

    private static func fmt(_ ratio: Double) -> String { String(format: "%.2f", ratio) }

    @discardableResult
    private static func write(_ view: some View, to url: URL) throws -> CGImage {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        guard let image = renderer.cgImage else { throw CollectorError.failed("Could not render \(url.lastPathComponent).") }
        try write(image, to: url)
        return image
    }

    private static func write(_ image: CGImage, to url: URL) throws {
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw CollectorError.failed("Could not encode \(url.lastPathComponent).") }
        try png.write(to: url)
    }

    private static func write(_ bitmap: Bitmap, to url: URL) throws {
        try write(try bitmap.image(), to: url)
    }
}

/// Simulated colour vision. Machado, Oliveira and Fernandes, "A Physiologically-based
/// Model for Simulation of Color Vision Deficiency" (IEEE TVCG 2009), severity 1.0.
private enum Vision: CaseIterable {
    case grayscale, protan, deutan, tritan

    var name: String { "\(self)" }

    private var matrix: [[Double]] {
        switch self {
        case .grayscale:
            [[0.2126, 0.7152, 0.0722], [0.2126, 0.7152, 0.0722], [0.2126, 0.7152, 0.0722]]
        case .protan:
            [[0.152286, 1.052583, -0.204868], [0.114503, 0.786281, 0.099216], [-0.003882, -0.048116, 1.051998]]
        case .deutan:
            [[0.367322, 0.860646, -0.227968], [0.280085, 0.672501, 0.047413], [-0.011820, 0.042940, 0.968881]]
        case .tritan:
            [[1.255528, -0.076749, -0.178779], [-0.078411, 0.930809, 0.147602], [0.004733, 0.691367, 0.303900]]
        }
    }

    func simulate(_ color: RGB) -> RGB {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        func encode(_ c: Double) -> Double {
            let v = min(1, max(0, c))
            return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055
        }
        let input = [linear(color.red), linear(color.green), linear(color.blue)]
        let out = matrix.map { row in zip(row, input).map(*).reduce(0, +) }
        return RGB(red: encode(out[0]), green: encode(out[1]), blue: encode(out[2]))
    }
}

/// An opaque sRGB RGBA8 copy of an image, with (0, 0) at the top left.
private struct Bitmap {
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

/// A stand-in for a macOS notification banner showing the alert's real text.
private struct NotificationPreview: View {
    let title: String
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Rendered notification content - not a screenshot of a real notification")
                .font(.system(size: 10))
                .foregroundStyle(Color(white: 0.35))
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color(white: 0.78))
                    .frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                    Text(message).font(.system(size: 13))
                }
                .foregroundStyle(Color(white: 0.1))
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(width: 344)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(white: 0.95)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color(white: 0.8)))
        }
        .padding(16)
        .background(Color.white)
    }
}
#endif
