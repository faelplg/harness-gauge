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
        let lastAttempt: Date?
        /// When each tool last had a good reading, as the store keeps it across failures.
        let lastReadings: [String: Date]?

        func tools(now: Date) -> [ToolStatus] {
            Status.tools(
                reports: reports, now: now, failure: failure, lastAttempt: lastAttempt, lastReadings: lastReadings ?? [:]
            )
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
///     HarnessGauge --render-captures <dir> --fixture <file>
@MainActor
enum Captures {
    private static let scale: CGFloat = 2
    /// The item captures, each mapped to the fixture that shows that state.
    private static let barStates: [(state: String, scenario: String)] = [
        ("lasts", "all-ok"), ("runs-out", "pace-attention"), ("reached", "codex-done"),
        ("old", "stale"), ("error", "error"), ("loading", "loading"),
        // Slice 1 of #34: Claude Code old data, an invalid value shown as
        // unavailable (never 0%), and a failed collector run after readings.
        ("old-claude", "claude-old"), ("invalid", "invalid-value"), ("collector-failure", "collector-failure"),
    ]
    private static let increaseContrastScenario = "pace-attention"
    /// The panel-attention capture (AC-G18, AC-G21): pace attention with the end mark.
    private static let attentionScenario = "pace-attention"
    /// AC-G17 content width budget. CDO accepted 149 pt of content with monospaced digits on 2026-12-15.
    private static let widthBudget: CGFloat = 149

    static func run(_ arguments: [String]) -> Int32 {
        guard let dirIndex = arguments.firstIndex(of: "--render-captures"), dirIndex + 1 < arguments.count,
              let fixtureIndex = arguments.firstIndex(of: "--fixture"), fixtureIndex + 1 < arguments.count
        else {
            FileHandle.standardError.write(Data("Usage: HarnessGauge --render-captures <dir> --fixture <file>\n".utf8))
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
            pass = try attentionPanels(fixture, to: dir) && pass
            let widthPass = widths(fixture)
            strings(fixture)
            try notification(fixture, to: dir)
            print("\nAll gates but the width budget: \(pass ? "PASS" : "FAIL")")
            print("Width budget (AC-G17, content width): \(widthPass ? "PASS" : "FAIL")")
            print("Overall: \(pass && widthPass ? "PASS" : "FAIL")")
            return pass && widthPass ? 0 : 1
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
        print("The item is rendered as the live one draws it: \(Int(BarView.fixtureHeight)) pt tall (the measured menu bar thickness; the live")
        print("item uses NSStatusBar.system.thickness) and no padding, since the status item is exactly as wide as its image.")
        print("All values are sampled from the rendered pixels, one row per segment (Claude Code, Codex, or the single empty glyph):")
        print("bg: the bar behind the item. %: the strongest pixel of the % (or the dash) vs bg, need 4.5.")
        print("logo: the strongest pixel of the logo box vs bg, need 3. glyph: the strongest pixel of the glyph box vs bg, need 3.")
        print("A region with no foreground pixels FAILS (\"missing\"). Loading has no % by design.\n")
        print("| capture | segment | bg | % | logo | glyph | pass |")
        print("| --- | --- | --- | --- | --- | --- | --- |")
        var pass = true
        for (state, scenarioName) in barStates {
            guard let scenario = fixture.scenarios.first(where: { $0.name == scenarioName }) else {
                print("| \(state) | | missing fixture \(scenarioName) | | | | NO |")
                pass = false
                continue
            }
            let segments = Bar.segments(scenario.tools(now: fixture.now))
            for theme in Theme.all {
                for background in theme.barBackgrounds {
                    for highlighted in [false, true] {
                        let suffix = theme.increaseContrast ? "-increase-contrast" : ""
                        let name = "item-\(state)-\(theme.appearance.rawValue)\(suffix)-\(background.hex.dropFirst().lowercased())"
                            + (highlighted ? "-hl" : "")
                        let behind = highlighted ? theme.barForeground.rgb.over(background, alpha: highlightAlpha) : background
                        // The item as drawn: fixture bar height, no padding (the item is its content).
                        let view = BarView(segments: segments, theme: theme, highlighted: highlighted)
                            .background(behind.color)
                        let bitmap = try Bitmap(try write(view, to: dir.appendingPathComponent("\(name).png")))
                        let bg = bitmap.rgb(at: (1, 1))
                        // Each segment on its own: the state under test is often on the Codex segment.
                        var x: CGFloat = 0
                        for segment in segments {
                            let width = BarRenderer.width([segment], theme: theme, scale: scale)
                            defer { x += width + BarView.segmentGap }
                            let region = { (start: CGFloat, length: CGFloat) -> Double? in
                                bitmap.crop(x: Int((x + start) * scale), width: Int(length * scale))
                                    .strongestContrast(against: bg, minimumPixels: 8)
                            }
                            let glyphStart: CGFloat = segment.tool == nil ? 0 : 16 + BarView.innerGap
                            let textStart = glyphStart + 14 + BarView.innerGap
                            func cell(_ value: Double?, need: Double, expected: Bool) -> (String, Bool) {
                                guard expected else { return ("n/a", true) }
                                guard let value else { return ("missing", false) }
                                return (fmt(value), value >= need)
                            }
                            let (textCell, textOK) = cell(
                                segment.text == nil ? nil : region(textStart, width - textStart), need: 4.5, expected: segment.text != nil)
                            let (logoCell, logoOK) = cell(
                                segment.tool == nil ? nil : region(0, 16), need: 3, expected: segment.tool != nil)
                            let (glyphCell, glyphOK) = cell(region(glyphStart, 14), need: 3, expected: true)
                            let ok = textOK && logoOK && glyphOK
                            pass = pass && ok
                            print("| \(name) | \(segment.tool?.name ?? "single") \(segment.glyph.rawValue) | \(bg.hex) | \(textCell) | \(logoCell) | \(glyphCell) | \(ok ? "yes" : "NO") |")
                        }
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
        print("text regions (sampled): every text of the panel publishes its frame and the colour it must use; in each frame,")
        print("the pixels of that colour (within 3/255) vs the sampled surface, need 4.5. A region with fewer than 8 such pixels is")
        print("\"missing\", and a row without its label, % or reason (or a tool without its name) is \"not drawn\"; both FAIL.")
        print("non-text min (computed): glyph, meter, track edge and focus constants vs the sampled surface. Need 3.\n")
        print("| capture | surface (sampled) | token | equal | regions | weakest region | failures | non-text min (computed) | pass |")
        print("| --- | --- | --- | --- | --- | --- | --- | --- | --- |")
        var pass = true
        for scenario in fixture.scenarios {
            for theme in Theme.all where !theme.increaseContrast || scenario.name == increaseContrastScenario {
                let suffix = theme.appearance.rawValue + (theme.increaseContrast ? "-increase-contrast" : "")
                let name = "panel-\(scenario.name)-\(suffix)"
                let tools = scenario.tools(now: fixture.now)
                let sink = RegionSink()
                let view = PanelContent(
                    tools: tools,
                    lastAttempt: scenario.lastAttempt, checkFailed: scenario.failure != nil,
                    now: fixture.now, theme: theme, isRefreshing: scenario.loading ?? false, animated: false
                )
                .padding(12)
                .background(Color(white: theme.appearance == .dark ? 0.1 : 0.85))
                .overlayPreferenceValue(CaptureRegionKey.self) { regions in
                    GeometryReader { proxy in
                        let _ = sink.record(regions.map { ($0.id, $0.color, proxy[$0.bounds]) })
                        Color.clear
                    }
                }
                let bitmap = try Bitmap(try write(view, to: dir.appendingPathComponent("\(name).png")))
                // Inside the panel's left padding, below the rounded corner.
                let surface = bitmap.rgb(at: (Int((12 + 6) * scale), Int((12 + 40) * scale)))
                let equal = surface.hex == theme.surface.hex
                // Every text region on its own, in the colour it must be drawn in.
                var failures: [String] = []
                var weakest: (id: String, ratio: Double)?
                for (id, color, rect) in sink.regions {
                    let found = bitmap.crop(rect.applying(CGAffineTransform(scaleX: scale, y: scale)))
                        .pixels(near: color, tolerance: 3)
                    guard found.count >= 8 else {
                        failures.append("\(id) missing")
                        continue
                    }
                    let ratio = found.map { $0.contrast(with: surface) }.min() ?? 0
                    if ratio < 4.5 { failures.append("\(id) \(fmt(ratio))") }
                    if weakest.map({ ratio < $0.ratio }) ?? true { weakest = (id, ratio) }
                }
                // Each row must publish its label, % and reason (old rows: no reason, the
                // age is on the tool's data-age line), and each tool its name.
                let ids = Set(sink.regions.map(\.0))
                var expected = ["title"]
                for status in tools where !tools.allSatisfy({ if case .notFound = $0.data { true } else { false } }) {
                    expected.append("\(status.tool.name) name")
                    for row in PanelText.rows(status, now: fixture.now) {
                        expected += (row.isOld ? ["label", "%"] : ["label", "%", "reason"]).map { "\(row.accessibilityLabel): \($0)" }
                    }
                }
                failures += expected.filter { !ids.contains($0) }.map { "\($0) not drawn" }
                let nonText = theme.nonTextColors.map { $0.rgb.contrast(with: surface) }.min() ?? 0
                let ok = equal && failures.isEmpty && nonText >= 3
                pass = pass && ok
                let weakestCell = weakest.map { "\(fmt($0.ratio)) (\($0.id))" } ?? "none"
                print("| \(name) | \(surface.hex) | \(theme.surface.hex) | \(equal ? "yes" : "NO") | \(sink.regions.count) | \(weakestCell) | \(failures.isEmpty ? "-" : failures.joined(separator: "; ")) | \(fmt(nonText)) | \(ok ? "yes" : "NO") |")
            }
        }
        return pass
    }

    /// AC-G18/AC-G21: the panel in pace attention, light and dark. Every meter
    /// publishes its frame: where the projection passes 100%, the end mark's
    /// pixels must stand above the track at its last points; elsewhere nothing
    /// may draw there; and no meter draws right of its track.
    private static func attentionPanels(_ fixture: CaptureFixture, to dir: URL) throws -> Bool {
        print("\n## Attention panel and the end mark (AC-G18, AC-G21)\n")
        print("panel-attention-<appearance>.png: the \(attentionScenario) fixture. Sampled per meter from the rendered pixels:")
        print("mark: state-colour pixels above the track at its last \(Int(MeterGeometry.markWidth)) pt (need >= 4 with an end mark, 0 without).")
        print("outside: state-colour pixels right of the track (need 0). reason: the row's reason line text.\n")
        print("| capture | meter | end mark expected | mark pixels | outside pixels | reason | pass |")
        print("| --- | --- | --- | --- | --- | --- | --- |")
        guard let scenario = fixture.scenarios.first(where: { $0.name == attentionScenario }) else {
            print("| missing fixture \(attentionScenario) | | | | | | NO |")
            return false
        }
        var pass = true
        var marks = 0
        for appearance in Appearance.allCases {
            let theme = Theme(appearance: appearance, increaseContrast: false)
            let name = "panel-attention-\(appearance.rawValue)"
            let tools = scenario.tools(now: fixture.now)
            let sink = MeterSink()
            let view = PanelContent(
                tools: tools, lastAttempt: scenario.lastAttempt, checkFailed: scenario.failure != nil,
                now: fixture.now, theme: theme, animated: false
            )
            .padding(12)
            .background(Color(white: appearance == .dark ? 0.1 : 0.85))
            .overlayPreferenceValue(MeterRegionKey.self) { meters in
                GeometryReader { proxy in
                    let _ = sink.record(meters.map { ($0.id, $0.color, $0.endMark, proxy[$0.bounds]) })
                    Color.clear
                }
            }
            let bitmap = try Bitmap(try write(view, to: dir.appendingPathComponent("\(name).png")))
            let reasons = Dictionary(tools.flatMap { PanelText.rows($0, now: fixture.now) }.map { ("\($0.accessibilityLabel): meter", $0.reason) },
                                     uniquingKeysWith: { a, _ in a })
            func count(_ rect: CGRect, _ color: RGB) -> Int {
                bitmap.crop(rect.applying(CGAffineTransform(scaleX: scale, y: scale))).pixels(near: color, tolerance: 24).count
            }
            for (id, color, endMark, rect) in sink.meters {
                let above = CGRect(x: rect.maxX - MeterGeometry.markWidth, y: rect.minY - MeterGeometry.markOverhang,
                                   width: MeterGeometry.markWidth, height: MeterGeometry.markOverhang)
                let right = CGRect(x: rect.maxX, y: rect.minY - MeterGeometry.markOverhang,
                                   width: 6, height: rect.height + 2 * MeterGeometry.markOverhang)
                let mark = count(above, color)
                let outside = count(right, color)
                let reason = reasons[id] ?? ""
                let ok = (endMark ? mark >= 4 : mark == 0) && outside == 0 && !reason.isEmpty
                if endMark { marks += 1 }
                pass = pass && ok
                print("| \(name) | \(id) | \(endMark ? "yes" : "no") | \(mark) | \(outside) | \(reason.isEmpty ? "MISSING" : reason) | \(ok ? "yes" : "NO") |")
            }
        }
        // The fixture exists to show the end mark: one per appearance at least.
        if marks < Appearance.allCases.count {
            print("| fixture | no meter with an end mark | | | | | NO |")
            pass = false
        }
        return pass
    }

    // MARK: Width and strings

    private static func widths(_ fixture: CaptureFixture) -> Bool {
        print("\n## Item width per fixture (computed from the BarView layout at 2x, not measured on the menu bar)\n")
        print("The live item adds the menu bar's own padding around this; run --measure on a real Mac for AC-G17.\n")
        print("AC-G17 counts content only (logos, glyphs, % and gaps), not the ~16 pt macOS adds. The % uses tabular digits.\n")
        print("| fixture | content width (pt) | within \(Int(widthBudget)) pt |")
        print("| --- | --- | --- |")
        var pass = true
        let theme = Theme(appearance: .light, increaseContrast: false)
        let widest = [BarSegment(tool: .claude, glyph: .reached, text: "100%"), BarSegment(tool: .codex, glyph: .reached, text: "100%")]
        let rows = [("two \"100%\" segments (widest)", widest)]
            + fixture.scenarios.map { ($0.name, Bar.segments($0.tools(now: fixture.now))) }
        for (name, segments) in rows {
            let width = BarRenderer.width(segments, theme: theme)
            let ok = width <= widthBudget
            pass = pass && ok
            let over = ok ? "yes" : "NO, over by \(String(format: "%.1f", width - widthBudget)) pt"
            print("| \(name) | \(String(format: "%.1f", width)) | \(over) |")
        }
        return pass
    }

    private static func strings(_ fixture: CaptureFixture) {
        print("\n## VoiceOver value of the item per fixture (label: \"\(Bar.accessibilityLabel)\")\n")
        for scenario in fixture.scenarios {
            print("- \(scenario.name): \(Bar.accessibilityValue(scenario.tools(now: fixture.now), now: fixture.now))")
        }
        print("\n## Panel header and data age per fixture: text | VoiceOver (design §4.7)\n")
        for scenario in fixture.scenarios {
            let loading = scenario.loading ?? false
            let failed = scenario.failure != nil
            let checked = PanelText.checked(lastAttempt: scenario.lastAttempt, isRefreshing: loading, checkFailed: failed, now: fixture.now) ?? "-"
            let spoken = PanelText.checked(
                lastAttempt: scenario.lastAttempt, isRefreshing: loading, checkFailed: failed, now: fixture.now, spoken: true
            ) ?? "-"
            print("- \(scenario.name) | header: \(checked) | \(spoken)")
            for status in scenario.tools(now: fixture.now) {
                guard let age = PanelText.dataAge(status, now: fixture.now) else { continue }
                print("- \(scenario.name) | \(status.tool.name): \(age) | \(PanelText.dataAge(status, now: fixture.now, spoken: true) ?? "")")
            }
        }
        print("\n## Panel rows per fixture: reason line, and VoiceOver label: value (AC-G15)\n")
        for scenario in fixture.scenarios {
            for status in scenario.tools(now: fixture.now) {
                for row in PanelText.rows(status, now: fixture.now) {
                    print("- \(scenario.name) | \(row.reason) | \(row.accessibilityLabel): \(row.accessibilityValue)")
                }
            }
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
/// Collects the panel's meters while ImageRenderer lays the panel out.
@MainActor
private final class MeterSink {
    private(set) var meters: [(String, RGB, Bool, CGRect)] = []

    func record(_ meters: [(String, RGB, Bool, CGRect)]) {
        self.meters = meters
    }
}

/// Collects the panel's text regions while ImageRenderer lays the panel out.
@MainActor
private final class RegionSink {
    private(set) var regions: [(String, RGB, CGRect)] = []

    func record(_ regions: [(String, RGB, CGRect)]) {
        self.regions = regions
    }
}
#endif
