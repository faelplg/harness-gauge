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
        let reduceTransparency: Bool
    }

    private static let wallpapers = [
        Wallpaper(name: "light", rgb: .white, reduceTransparency: false),
        Wallpaper(name: "dark", rgb: .black, reduceTransparency: false),
        Wallpaper(name: "reduce-transparency", rgb: .white, reduceTransparency: true),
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
        print("Contrast: foreground colours are the constants the pill draws; the backing is sampled")
        print("from the rendered pixels (and the computed composite is shown next to it).")
        print("Liquid Glass itself is not drawn by ImageRenderer; the solid backing sits over it.\n")
        print("| capture | backing (sampled) | backing (computed) | text min | glyph min | pass |")
        print("| --- | --- | --- | --- | --- | --- |")
        for scenario in fixture.scenarios {
            let rows = Gauge.rows(reports: scenario.reports, now: fixture.now)
            for wallpaper in wallpapers {
                let view = PillSummary(rows: rows)
                    .background(Backing(reduceTransparency: wallpaper.reduceTransparency))
                    .environment(\.colorScheme, .dark)
                    .padding(margin)
                    .background(wallpaper.rgb.color)
                let name = "pill-\(scenario.name)-\(wallpaper.name)"
                let image = try write(view, to: dir.appendingPathComponent("\(name).png"))

                // Between the backing's edge (margin + 2) and the summary glyph (margin + 12).
                let sampled = try pixel(image, x: (margin + 6) * scale, y: CGFloat(image.height) / 2)
                let computed = Palette.backing.over(
                    wallpaper.rgb, alpha: Palette.backingOpacity(reduceTransparency: wallpaper.reduceTransparency)
                )
                let texts = [Palette.muted] + rows.map(\.state.textColor)
                let glyphs = [Gauge.summary(rows).tint] + rows.map(\.state.tint)
                let text = texts.map { $0.contrast(with: sampled) }.min() ?? 0
                let glyph = glyphs.map { $0.contrast(with: sampled) }.min() ?? 0
                let pass = text >= 4.5 && glyph >= 3
                allPass = allPass && pass
                print("| \(name) | \(sampled.hex) | \(computed.hex) | \(fmt(text)):1 | \(fmt(glyph)):1 | \(pass ? "yes" : "NO") |")
            }
        }

        let note = NotificationPreview(title: fixture.notification.title, message: fixture.notification.body)
        try write(note, to: dir.appendingPathComponent("notification-rendered.png"))
        print("\nnotification-rendered.png: rendered notification content (title \"\(fixture.notification.title)\",")
        print("body \"\(fixture.notification.body)\"), not a screenshot of a real macOS notification.")
        return allPass ? 0 : 1
    }

    private static func fmt(_ ratio: Double) -> String { String(format: "%.2f", ratio) }

    @discardableResult
    private static func write(_ view: some View, to url: URL) throws -> CGImage {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        guard let image = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw CollectorError.failed("Could not render \(url.lastPathComponent).") }
        try png.write(to: url)
        return image
    }

    /// The sRGB colour of one rendered pixel, with (0, 0) at the top left.
    private static func pixel(_ image: CGImage, x: CGFloat, y: CGFloat) throws -> RGB {
        var bytes = [UInt8](repeating: 0, count: 4)
        guard let crop = image.cropping(to: CGRect(x: Int(x), y: Int(y), width: 1, height: 1)),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { throw CollectorError.failed("Could not sample the capture.") }
        context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return RGB(red: Double(bytes[0]) / 255, green: Double(bytes[1]) / 255, blue: Double(bytes[2]) / 255)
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
