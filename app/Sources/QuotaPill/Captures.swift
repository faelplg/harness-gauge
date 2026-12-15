#if DEBUG
import AppKit
import SwiftUI

/// Fixture readings for the captures and the --measure check. Fictional data
/// only; `scripts/render-captures.ts` writes it.
struct CaptureFixture: Decodable {
    struct Scenario: Decodable {
        let name: String
        let reports: [HarnessReport]
        let loading: Bool?
        let failure: String?
        let lastUpdated: Date?
        let lastAttempt: Date?

        func tools(now: Date) -> [ToolStatus] {
            Status.tools(reports: reports, now: now, isLoading: loading ?? false, failure: failure, lastAttempt: lastAttempt)
        }
    }

    struct Notification: Decodable {
        let title: String
        let body: String
    }

    let now: Date
    let scenarios: [Scenario]
    let notification: Notification
}

/// Debug builds only: renders the menu bar item, the panel and the glyph
/// sheets from fixture readings to PNG, and prints the contrast, shape and
/// width tables. It opens no window, takes no screenshot of the desktop and
/// changes no wallpaper or setting.
///
///     QuotaPill --render-captures <dir> --fixture <file>
@MainActor
enum Captures {
    private static let scale: CGFloat = 2
    /// The item captures, each mapped to the fixture that shows that state.
    private static let barStates: [(state: String, scenario: String)] = [
        ("lasts", "all-ok"), ("runs-out", "attention"), ("reached", "codex-done"),
        ("old", "stale"), ("error", "error"), ("loading", "loading"),
    ]
    private static let increaseContrastScenario = "attention"
    private static let widthBudget: CGFloat = 145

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
            var pass = true
            pass = try renderBar(fixture, to: dir) && pass
            pass = barColours() && pass
            pass = try logos(to: dir) && pass
            pass = try glyphSheets(to: dir) && pass
            pass = try renderPanels(fixture, to: dir) && pass
            pass = widths(fixture) && pass
            strings(fixture)
            try notification(fixture, to: dir)
            print("\nOverall: \(pass ? "PASS" : "FAIL")")
            return pass ? 0 : 1
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            return 1
        }
    }

    // MARK: Menu bar item

    private static func renderBar(_ fixture: CaptureFixture, to dir: URL) throws -> Bool {
        print("## Menu bar item (AC-G11, AC-G12, AC-G18)\n")
        print("Each item is BarView, the view the live item draws, rendered over a flat menu bar colour.")
        print("bg: sampled from the rendered pixels. fg: the bar foreground constant composited over the sampled bg (computed).")
        print("text min: % and logo colour vs bg (computed from the constant, over the sampled bg).")
        print("glyph min: each glyph's state colour vs bg (computed). glyph core: the strongest glyph pixel vs bg (sampled).\n")
        print("| capture | bg (sampled) | fg (computed) | text min | glyph min | glyph core (sampled) | pass |")
        print("| --- | --- | --- | --- | --- | --- | --- |")
        var pass = true
        for (state, scenarioName) in barStates {
            guard let scenario = fixture.scenarios.first(where: { $0.name == scenarioName }) else {
                print("| \(state) | missing fixture \(scenarioName) | | | | | NO |")
                pass = false
                continue
            }
            let segments = Bar.segments(scenario.tools(now: fixture.now))
            for theme in Theme.all where !theme.increaseContrast {
                for background in theme.barBackgrounds {
                    let name = "item-\(state)-\(theme.appearance.rawValue)-\(background.hex.dropFirst().lowercased())"
                    let view = BarView(segments: segments, theme: theme)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 1)
                        .background(background.color)
                    let bitmap = try Bitmap(try write(view, to: dir.appendingPathComponent("\(name).png")))
                    let bg = bitmap.rgb(at: (1, 1))
                    let fg = theme.barForeground.over(bg)
                    let text = fg.contrast(with: bg)
                    let glyph = segments.map { theme.tint($0.glyph).contrast(with: bg) }.min() ?? 0
                    let core = bitmap.strongestContrast(against: bg) { !$0.isNeutral }
                    let ok = text >= 4.5 && glyph >= 3
                    pass = pass && ok
                    print("| \(name) | \(bg.hex) | \(fg.hex) | \(fmt(text)) | \(fmt(glyph)) | \(core.map(fmt) ?? "-") | \(ok ? "yes" : "NO") |")
                }
            }
        }
        return pass
    }

    /// Glyph, logo and % colours against every AC-G11 bar background, from the constants.
    private static func barColours() -> Bool {
        print("\n## Item colours vs the six bar backgrounds (computed from the Theme constants)\n")
        print("Glyph inner marks are knocked out, so they show the bar itself: inner mark vs fill = fill vs bar.")
        print("The % and the logos use the bar foreground in every state (CDO rule 1).\n")
        var pass = true
        for theme in Theme.all {
            let backgrounds = theme.barBackgrounds
            print("| \(theme.name) | " + backgrounds.map(\.hex).joined(separator: " | ") + " | min | need |")
            print("| --- |" + String(repeating: " --- |", count: backgrounds.count + 2))
            var rows: [(String, [Double], Double)] = GlyphKind.allCases.map { kind in
                ("glyph \(kind.rawValue) (inner mark vs fill)", backgrounds.map { theme.tint(kind).contrast(with: $0) }, 3)
            }
            rows.append(("% text and logo (bar foreground)", backgrounds.map { theme.barForeground.over($0).contrast(with: $0) }, 4.5))
            for (name, ratios, need) in rows {
                let min = ratios.min() ?? 0
                pass = pass && min >= need
                print("| \(name) | " + ratios.map(fmt).joined(separator: " | ") + " | \(fmt(min)) | \(fmt(need)) |")
            }
            print("")
        }
        return pass
    }

    /// AC-G22: logos are monochrome (neutral grey pixels) and reach 3:1 on every bar.
    private static func logos(to dir: URL) throws -> Bool {
        print("## Vendor logos in the bar (AC-G22, sampled from rendered pixels)\n")
        print("core: the strongest logo pixel vs bg. spread: the largest channel difference in any logo pixel (0 = pure grey).\n")
        print("| theme | bg | Claude core | OpenAI core | spread max | box | pass |")
        print("| --- | --- | --- | --- | --- | --- | --- |")
        var pass = true
        for theme in Theme.all {
            for background in theme.barBackgrounds {
                var cores: [Double] = []
                var spread = 0
                for tool in Tool.allCases {
                    let view = LogoView(tool: tool, color: theme.barForeground.color)
                        .padding(2)
                        .background(background.color)
                    let bitmap = try Bitmap(try image(view))
                    let bg = bitmap.rgb(at: (0, 0))
                    cores.append(bitmap.strongestContrast(against: bg) { _ in true } ?? 0)
                    spread = max(spread, bitmap.maxSpread(differingFrom: bg))
                }
                let ok = (cores.min() ?? 0) >= 3 && spread <= 3
                pass = pass && ok
                print("| \(theme.name) | \(background.hex) | \(fmt(cores[0])) | \(fmt(cores[1])) | \(spread) | 16x16 pt | \(ok ? "yes" : "NO") |")
            }
        }
        for appearance in Appearance.allCases {
            let theme = Theme(appearance: appearance, increaseContrast: false)
            let view = HStack(spacing: 8) {
                ForEach(Tool.allCases) { LogoView(tool: $0, color: theme.barForeground.color) }
            }
            .padding(8)
            .background(theme.barBackgrounds[1].color)
            try write(view, to: dir.appendingPathComponent("logos-\(appearance.rawValue).png"))
        }
        return pass
    }

    // MARK: Glyphs and colour vision

    /// AC-G13: the glyph set on light and dark bars, simulated for grayscale,
    /// protan, deutan and tritan. Every glyph reaches 3:1 and every pair differs
    /// in shape (1 - IoU >= 0.3), data-state glyphs included (CDO rule 2).
    private static func glyphSheets(to dir: URL) throws -> Bool {
        print("\n## Colour-vision sheet (AC-G13)\n")
        print("Matrices: Machado, Oliveira and Fernandes (2009), severity 1.0, on linear sRGB; grayscale is WCAG luminance.")
        print("glyph min (computed): each simulated state colour vs the simulated bar colour.")
        print("glyph core (sampled): the strongest pixel of each glyph cell vs the bar, in the simulated capture.")
        print("visible: fewest pixels in any glyph mask (>= \(GlyphCheck.minVisiblePixels)). shape: smallest pairwise 1 - IoU of the masks (>= \(GlyphCheck.minShapeDistance)), all \(GlyphKind.allCases.count) glyphs.\n")
        print("| bar | simulation | glyph min (computed) | glyph core min (sampled) | visible | shape | pass |")
        print("| --- | --- | --- | --- | --- | --- | --- |")
        let cell: CGFloat = 24
        let sheetScale: CGFloat = 4
        var pass = true
        for appearance in Appearance.allCases {
            let theme = Theme(appearance: appearance, increaseContrast: false)
            let bar = theme.barBackgrounds[1]
            let sheet = HStack(spacing: 0) {
                ForEach(GlyphKind.allCases, id: \.self) { kind in
                    GlyphView(kind: kind, color: theme.tint(kind).color).frame(width: cell, height: cell)
                }
            }
            .background(bar.color)
            let renderer = ImageRenderer(content: sheet)
            renderer.scale = sheetScale
            guard let cgImage = renderer.cgImage else { throw CollectorError.failed("Could not render the glyph sheet.") }
            let bitmap = try Bitmap(cgImage)
            try write(cgImage, to: dir.appendingPathComponent("glyphs-\(appearance.rawValue).png"))
            let cellPixels = Int(cell * sheetScale)
            for vision in Vision.allCases {
                let simulated = bitmap.map(vision.simulate)
                try write(simulated, to: dir.appendingPathComponent("sim-\(vision.name)-glyphs-\(appearance.rawValue).png"))
                let simulatedBar = vision.simulate(bar)
                let computed = GlyphKind.allCases.map { vision.simulate(theme.tint($0)).contrast(with: simulatedBar) }.min() ?? 0
                var masks: [[Bool]] = []
                var cores: [Double] = []
                for index in GlyphKind.allCases.indices {
                    let crop = simulated.crop(x: index * cellPixels, width: cellPixels)
                    let bg = crop.rgb(at: (0, 0))
                    masks.append(crop.mask(differingFrom: bg))
                    cores.append(crop.strongestContrast(against: bg) { _ in true } ?? 0)
                }
                let shapes = GlyphCheck.evaluate(masks)
                let ok = computed >= 3 && (cores.min() ?? 0) >= 3 && shapes.pass
                pass = pass && ok
                print("| \(appearance.rawValue) \(bar.hex) | \(vision.name) | \(fmt(computed)) | \(fmt(cores.min() ?? 0)) | \(shapes.visibleMin) | \(fmt(shapes.distanceMin)) | \(ok ? "yes" : "NO") |")
                if vision == .grayscale, masks.count >= 2 {
                    // Self-check: two states with the same silhouette and mark must fail.
                    let duplicated = [masks[0], masks[0]] + masks.dropFirst(2)
                    let rejected = !GlyphCheck.evaluate(duplicated).pass
                    pass = pass && rejected
                    print("| \(appearance.rawValue) | self-check: one glyph drawn twice | - | - | - | \(fmt(GlyphCheck.evaluate(duplicated).distanceMin)) | \(rejected ? "fails as expected" : "NO, passed") |")
                }
            }
        }
        return pass
    }

    // MARK: Panel

    private static func renderPanels(_ fixture: CaptureFixture, to dir: URL) throws -> Bool {
        print("\n## Panel (AC-G11, AC-G12, AC-G18, AC-G20)\n")
        print("Each panel is PanelContent, the view the live panel draws, rendered alone (no window, no desktop).")
        print("surface: sampled from the rendered pixels, compared with the token hex (AC-G20).")
        print("text min / non-text min: the Theme text and non-text constants vs the sampled surface (computed).\n")
        print("| capture | surface (sampled) | token | equal | text min | non-text min | pass |")
        print("| --- | --- | --- | --- | --- | --- | --- |")
        var pass = true
        for scenario in fixture.scenarios {
            for theme in Theme.all where !theme.increaseContrast || scenario.name == increaseContrastScenario {
                let suffix = theme.appearance.rawValue + (theme.increaseContrast ? "-increase-contrast" : "")
                let name = "panel-\(scenario.name)-\(suffix)"
                let view = PanelContent(
                    tools: scenario.tools(now: fixture.now),
                    updated: PanelText.updated(lastUpdated: scenario.lastUpdated, isLoading: scenario.loading ?? false, now: fixture.now),
                    now: fixture.now, theme: theme, isRefreshing: scenario.loading ?? false, animated: false
                )
                .padding(12)
                .background(Color(white: theme.appearance == .dark ? 0.1 : 0.85))
                let bitmap = try Bitmap(try write(view, to: dir.appendingPathComponent("\(name).png")))
                // Inside the panel's left padding, below the rounded corner.
                let surface = bitmap.rgb(at: (Int((12 + 6) * scale), Int((12 + 40) * scale)))
                let equal = surface.hex == theme.surface.hex
                let text = theme.textColors.map { $0.rgb.contrast(with: surface) }.min() ?? 0
                let nonText = theme.nonTextColors.map { $0.rgb.contrast(with: surface) }.min() ?? 0
                let ok = equal && text >= 4.5 && nonText >= 3
                pass = pass && ok
                print("| \(name) | \(surface.hex) | \(theme.surface.hex) | \(equal ? "yes" : "NO") | \(fmt(text)) | \(fmt(nonText)) | \(ok ? "yes" : "NO") |")
            }
        }
        return pass
    }

    // MARK: Width and strings

    private static func widths(_ fixture: CaptureFixture) -> Bool {
        print("\n## Item width per fixture (computed from the BarView layout, not measured on the menu bar)\n")
        print("The live item adds the menu bar's own padding around this; run --measure on a real Mac for AC-G17.\n")
        print("| fixture | content width (pt) | within \(Int(widthBudget)) pt |")
        print("| --- | --- | --- |")
        var pass = true
        let theme = Theme(appearance: .light, increaseContrast: false)
        for scenario in fixture.scenarios {
            let width = BarRenderer.width(Bar.segments(scenario.tools(now: fixture.now)), theme: theme)
            let ok = width <= widthBudget
            pass = pass && ok
            print("| \(scenario.name) | \(String(format: "%.1f", width)) | \(ok ? "yes" : "NO") |")
        }
        return pass
    }

    private static func strings(_ fixture: CaptureFixture) {
        print("\n## VoiceOver value of the item per fixture (label: \"\(Bar.accessibilityLabel)\")\n")
        for scenario in fixture.scenarios {
            print("- \(scenario.name): \(Bar.accessibilityValue(scenario.tools(now: fixture.now), now: fixture.now))")
        }
    }

    private static func notification(_ fixture: CaptureFixture, to dir: URL) throws {
        let note = NotificationPreview(title: fixture.notification.title, message: fixture.notification.body)
        try write(note, to: dir.appendingPathComponent("notification-rendered.png"))
        print("\nnotification-rendered.png: rendered notification content (title \"\(fixture.notification.title)\",")
        print("body \"\(fixture.notification.body)\"), not a screenshot of a real macOS notification.")
    }

    // MARK: Helpers

    private static func fmt(_ ratio: Double) -> String { String(format: "%.2f", ratio) }

    private static func image(_ view: some View) throws -> CGImage {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        guard let image = renderer.cgImage else { throw CollectorError.failed("Could not render a capture.") }
        return image
    }

    @discardableResult
    private static func write(_ view: some View, to url: URL) throws -> CGImage {
        let image = try image(view)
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

private extension RGB {
    /// Pure grey within 3/255 per channel.
    var isNeutral: Bool { spread <= 3 }

    var spread: Int {
        let channels = [red, green, blue].map { Int(($0 * 255).rounded()) }
        return (channels.max() ?? 0) - (channels.min() ?? 0)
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

    private var pixels: [RGB] {
        (0..<height).flatMap { y in (0..<width).map { x in rgb(at: (x, y)) } }
    }

    /// The strongest contrast between `background` and any pixel that passes `include`
    /// and visibly differs from it; nil when there is none.
    func strongestContrast(against background: RGB, where include: (RGB) -> Bool) -> Double? {
        pixels.filter { $0 != background && include($0) }.map { $0.contrast(with: background) }.max()
    }

    /// The largest channel spread among pixels that differ from `background`.
    func maxSpread(differingFrom background: RGB) -> Int {
        pixels.filter { $0 != background }.map(\.spread).max() ?? 0
    }

    /// Pixels that stand out from `background`.
    func mask(differingFrom background: RGB) -> [Bool] {
        pixels.map { abs($0.luminance - background.luminance) > 0.02 || $0.contrast(with: background) > 1.15 }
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

/// A stand-in for a macOS notification banner showing the alert's real text.
private struct NotificationPreview: View {
    let title: String
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Rendered notification content - not a screenshot of a real notification")
                .font(Typography.secondary)
                .foregroundStyle(Color(white: 0.35))
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color(white: 0.78))
                    .frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Typography.primary)
                    Text(message).font(Typography.primaryRegular)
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
