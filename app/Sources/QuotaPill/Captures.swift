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
            Status.tools(reports: reports, now: now, failure: failure, lastAttempt: lastAttempt)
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

    /// Opacity of the simulated pressed-item highlight: the bar foreground over
    /// the bar, as macOS draws a selected menu bar item.
    private static let highlightAlpha = 0.18

    private static func renderBar(_ fixture: CaptureFixture, to dir: URL) throws -> Bool {
        print("## Menu bar item (AC-G11, AC-G12, AC-G18)\n")
        print("Each item is BarView, the view the live item draws, rendered over a flat menu bar colour, in every theme")
        print("(light, dark, each with Increase Contrast) and pressed (\"hl\": the bar foreground at \(Int(highlightAlpha * 100))% under the item,")
        print("a simulation of the macOS highlight while the panel is open; the pressed item draws its glyph in the bar foreground).")
        print("All values in this table are sampled from the rendered pixels of the first tool segment:")
        print("bg: the bar behind the item. %: the strongest pixel of the % (or the dash) vs bg, need 4.5.")
        print("logo: the strongest pixel of the logo box vs bg, need 3. glyph: the strongest pixel of the glyph box vs bg, need 3.")
        print("A region with no foreground pixels FAILS (\"missing\"). Loading has no % by design.\n")
        print("| capture | bg | % | logo | glyph | pass |")
        print("| --- | --- | --- | --- | --- | --- |")
        var pass = true
        for (state, scenarioName) in barStates {
            guard let scenario = fixture.scenarios.first(where: { $0.name == scenarioName }) else {
                print("| \(state) | missing fixture \(scenarioName) | | | | NO |")
                pass = false
                continue
            }
            let segments = Bar.segments(scenario.tools(now: fixture.now))
            guard let first = segments.first else { continue }
            for theme in Theme.all {
                for background in theme.barBackgrounds {
                    for highlighted in [false, true] {
                        let suffix = theme.increaseContrast ? "-increase-contrast" : ""
                        let name = "item-\(state)-\(theme.appearance.rawValue)\(suffix)-\(background.hex.dropFirst().lowercased())"
                            + (highlighted ? "-hl" : "")
                        let behind = highlighted ? theme.barForeground.rgb.over(background, alpha: highlightAlpha) : background
                        let view = BarView(segments: segments, theme: theme, highlighted: highlighted)
                            .padding(.horizontal, 8)
                            .background(behind.color)
                        let bitmap = try Bitmap(try write(view, to: dir.appendingPathComponent("\(name).png")))
                        let bg = bitmap.rgb(at: (1, 1))
                        let region = { (start: CGFloat, width: CGFloat) -> Double? in
                            bitmap.crop(x: Int((8 + start) * scale), width: Int(width * scale))
                                .strongestContrast(against: bg, minimumPixels: 8)
                        }
                        let logo = first.tool == nil ? nil : region(0, 16)
                        let glyphStart: CGFloat = first.tool == nil ? 0 : 18
                        let glyph = region(glyphStart, 14)
                        let text = first.text == nil ? nil : region(glyphStart + 16, 24)
                        func cell(_ value: Double?, need: Double, expected: Bool) -> (String, Bool) {
                            guard expected else { return ("n/a", true) }
                            guard let value else { return ("missing", false) }
                            return (fmt(value), value >= need)
                        }
                        let (textCell, textOK) = cell(text, need: 4.5, expected: first.text != nil)
                        let (logoCell, logoOK) = cell(logo, need: 3, expected: first.tool != nil)
                        let (glyphCell, glyphOK) = cell(glyph, need: 3, expected: true)
                        let ok = textOK && logoOK && glyphOK
                        pass = pass && ok
                        print("| \(name) | \(bg.hex) | \(textCell) | \(logoCell) | \(glyphCell) | \(ok ? "yes" : "NO") |")
                    }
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
        print("text (sampled): for each text colour (text, muted, accent), the rendered pixels of that colour (within 3/255),")
        print("vs the sampled surface; a colour with fewer than 20 pixels is \"missing\" and FAILS. Need 4.5.")
        print("non-text min (computed): glyph, meter, track edge and focus constants vs the sampled surface. Need 3.\n")
        print("| capture | surface (sampled) | token | equal | text (sampled) | non-text min (computed) | pass |")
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
                // Text as drawn: the pixels of each text colour, found in the capture.
                var roles: [String] = []
                var textMin = Double.infinity
                var textOK = true
                for (role, color) in theme.textColors {
                    let found = bitmap.pixels(near: color, tolerance: 3)
                    guard found.count >= 20 else {
                        roles.append("\(role) missing")
                        textOK = false
                        continue
                    }
                    let ratio = found.map { $0.contrast(with: surface) }.min() ?? 0
                    textMin = min(textMin, ratio)
                    roles.append("\(role) \(fmt(ratio))")
                }
                textOK = textOK && textMin >= 4.5
                let nonText = theme.nonTextColors.map { $0.rgb.contrast(with: surface) }.min() ?? 0
                let ok = equal && textOK && nonText >= 3
                pass = pass && ok
                print("| \(name) | \(surface.hex) | \(theme.surface.hex) | \(equal ? "yes" : "NO") | \(roles.joined(separator: ", ")) | \(fmt(nonText)) | \(ok ? "yes" : "NO") |")
            }
        }
        return pass
    }

    // MARK: Width and strings

    private static func widths(_ fixture: CaptureFixture) -> Bool {
        print("\n## Item width per fixture (computed from the BarView layout at 2x, not measured on the menu bar)\n")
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
