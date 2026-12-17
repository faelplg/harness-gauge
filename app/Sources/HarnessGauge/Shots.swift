#if DEBUG
import AppKit
import CryptoKit
import SwiftUI

/// Debug builds only: the UI pre-review shots (#48). Renders the panel and the
/// menu bar item, the views the live app draws, straight to PNG from the
/// fixture readings, and writes `manifest.json` listing exactly those PNGs.
/// It opens no window, takes no screenshot and reads no setting, so two runs
/// on the same commit write the same bytes: the clock is the fixture's `now`,
/// the scale is fixed, and locale, time zone and calendar are pinned.
///
///     HarnessGauge --render-shots <dir> --fixture <file> --pr <number> --sha <commit>
///
/// Known limitation: the images show no real menu bar (a flat colour stands in
/// for it) and no panel shadow.
@MainActor
enum Shots {
    static let scale: CGFloat = 2

    /// The panel states a UI pre-review looks at, each mapped to the fixture that shows it.
    static let states: [(state: String, scenario: String)] = [
        ("lasts", "all-ok"), ("runs-out", "pace-attention"), ("reached", "codex-done"),
        ("old-data", "stale"), ("error", "error"), ("loading", "loading"), ("empty", "empty"),
    ]

    /// The appearance of the Increase Contrast pass: one pass covering every state.
    static let increaseContrastAppearance = Appearance.light

    /// One PNG of the set: its file name and how to draw it.
    struct Shot {
        let file: String
        let kind: String
        let state: String
        let appearance: Appearance
        let increaseContrast: Bool
        /// The menu bar colour behind the item, for menu bar shots.
        let background: RGB?
    }

    /// Every shot, in a fixed order: the panel in light and dark per state, the
    /// Increase Contrast pass, then the item on each AC-G11 bar background.
    static var plan: [Shot] {
        var shots: [Shot] = []
        for (state, _) in states {
            for appearance in Appearance.allCases {
                shots.append(Shot(file: "panel-\(state)-\(appearance.rawValue).png", kind: "panel", state: state,
                                  appearance: appearance, increaseContrast: false, background: nil))
            }
        }
        for (state, _) in states {
            shots.append(Shot(file: "panel-\(state)-increase-contrast.png", kind: "panel", state: state,
                              appearance: increaseContrastAppearance, increaseContrast: true, background: nil))
        }
        for (state, _) in states {
            for appearance in Appearance.allCases {
                for background in Theme(appearance: appearance, increaseContrast: false).barBackgrounds {
                    shots.append(Shot(file: "menubar-\(state)-\(background.hex.dropFirst().lowercased()).png", kind: "menubar",
                                      state: state, appearance: appearance, increaseContrast: false, background: background))
                }
            }
        }
        return shots
    }

    static func run(_ arguments: [String]) -> Int32 {
        func value(_ flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }
        guard let dir = value("--render-shots"), let fixturePath = value("--fixture"),
              let pr = value("--pr").flatMap(Int.init), let sha = value("--sha")
        else {
            FileHandle.standardError.write(Data("Usage: HarnessGauge --render-shots <dir> --fixture <file> --pr <number> --sha <commit>\n".utf8))
            return 2
        }
        do {
            let fixture = try Collector.decoder.decode(CaptureFixture.self, from: Data(contentsOf: URL(fileURLWithPath: fixturePath)))
            let files = try render(fixture, pr: pr, sha: sha, to: URL(fileURLWithPath: dir, isDirectory: true))
            print("Wrote \(files.count) PNGs and manifest.json to \(dir)")
            return 0
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            return 1
        }
    }

    /// Why a warmup pass and a check pass: the renderer behind ImageRenderer
    /// keeps a private, process-wide cache keyed by what it draws, and after
    /// two or three renders of the same content it draws text, symbols and
    /// filled circles from that cache, with antialiased edges 1-4/255 apart.
    /// So `render` draws the whole plan once and throws it away, draws each
    /// shot once and writes it, then draws everything once more and compares
    /// the bytes. No render is repeated until it matches: a shot that changes
    /// fails the run, and the manifest is written only after the check passes.
    typealias Draw = (Shot) throws -> Data

    /// Renders every shot into `dir` and writes the manifest. Returns the PNG
    /// names, in plan order. `draw` draws one shot once; tests inject their own.
    @discardableResult
    static func render(_ fixture: CaptureFixture, pr: Int, sha: String, to dir: URL, draw: Draw? = nil) throws -> [String] {
        let draw = draw ?? { try self.draw($0, fixture: fixture) }
        let manifestURL = dir.appendingPathComponent("manifest.json")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // A manifest left from an earlier run must not vouch for this one.
        if FileManager.default.fileExists(atPath: manifestURL.path) { try FileManager.default.removeItem(at: manifestURL) }

        for shot in plan { _ = try draw(shot) }
        var written: [(shot: Shot, png: Data)] = []
        for shot in plan {
            let png = try draw(shot)
            try png.write(to: dir.appendingPathComponent(shot.file), options: .atomic)
            written.append((shot, png))
        }
        let changed = try written.filter { try draw($0.shot) != $0.png }.map(\.shot.file)
        guard changed.isEmpty else {
            throw CollectorError.failed("These shots drew different bytes in the check pass: \(changed.joined(separator: ", ")).")
        }

        let entries = written.map { shot, png in
            Manifest.File(
                file: shot.file, kind: shot.kind, state: shot.state, appearance: shot.appearance.rawValue,
                increaseContrast: shot.increaseContrast, background: shot.background?.hex,
                sha256: SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
            )
        }
        let manifest = Manifest(
            pr: pr, sha: sha, fixtureNow: ISO8601DateFormatter().string(from: fixture.now), scale: Int(scale),
            limitations: "Rendered offscreen from fictitious fixtures: no real menu bar (a flat colour stands in for it) and no panel shadow.",
            files: entries
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try (encoder.encode(manifest) + Data("\n".utf8)).write(to: manifestURL, options: .atomic)
        return entries.map(\.file)
    }

    /// The PNG bytes of one shot drawn on its own: the same warmup pass as
    /// `render`, then the shot once, so it gives the bytes the command writes.
    static func png(_ shot: Shot, fixture: CaptureFixture) throws -> Data {
        for warmup in plan { _ = try draw(warmup, fixture: fixture) }
        return try draw(shot, fixture: fixture)
    }

    /// Draws one shot once.
    private static func draw(_ shot: Shot, fixture: CaptureFixture) throws -> Data {
        guard let scenarioName = states.first(where: { $0.state == shot.state })?.scenario,
              let scenario = fixture.scenarios.first(where: { $0.name == scenarioName })
        else { throw CollectorError.failed("No fixture for the \(shot.state) state.") }
        let theme = Theme(appearance: shot.appearance, increaseContrast: shot.increaseContrast)
        let tools = scenario.tools(now: fixture.now)
        let image: CGImage?
        if let background = shot.background {
            // The item as drawn: the bar height, no padding, over a flat bar colour.
            image = render(BarView(segments: Bar.segments(tools), theme: theme).background(background.color), theme: theme)
        } else {
            // The panel as drawn, on the same neutral backdrop as the captures.
            image = render(
                PanelContent(
                    tools: tools, lastAttempt: scenario.lastAttempt, checkFailed: scenario.failure != nil,
                    now: fixture.now, theme: theme, isRefreshing: scenario.loading ?? false, animated: false
                )
                .padding(12)
                .background(Color(white: shot.appearance == .dark ? 0.1 : 0.85)),
                theme: theme
            )
        }
        guard let png = image.flatMap({ NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) })
        else { throw CollectorError.failed("Could not render \(shot.file).") }
        return png
    }

    /// Renders a view at the fixed scale with locale, time zone, calendar and
    /// colour scheme pinned, so nothing comes from the Mac's settings.
    private static func render(_ view: some View, theme: Theme) -> CGImage? {
        let pinned = view
            .environment(\.locale, Locale(identifier: "en_US_POSIX"))
            .environment(\.timeZone, TimeZone(identifier: "UTC")!)
            .environment(\.calendar, Calendar(identifier: .gregorian))
            .environment(\.layoutDirection, .leftToRight)
            .environment(\.colorScheme, theme.appearance == .dark ? .dark : .light)
            .environment(\.showsFocusRing, false)
        let renderer = ImageRenderer(content: pinned)
        renderer.scale = scale
        return renderer.cgImage
    }

    struct Manifest: Encodable {
        struct File: Encodable {
            let file: String
            let kind: String
            let state: String
            let appearance: String
            let increaseContrast: Bool
            let background: String?
            let sha256: String
        }

        let pr: Int
        let sha: String
        let fixtureNow: String
        let scale: Int
        let limitations: String
        let files: [File]
    }
}
#endif
